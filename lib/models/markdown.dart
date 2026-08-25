/// A small Markdown parser for the subset language models actually emit.
///
/// ## Why this is hand-written
///
/// `flutter_markdown` is discontinued upstream ("This project has been
/// discontinued, and will not receive further updates"), leaving a community
/// fork as the only drop-in. Given what `record_linux` cost this project, a
/// pure-rendering concern with no platform channels is not worth that risk —
/// especially when the input is not arbitrary Markdown but the narrow subset a
/// chat model produces: emphasis, code, lists, headings, quotes, rules, and
/// the occasional table.
///
/// ## The property that matters most: tolerance
///
/// `message_bubble.dart` originally refused Markdown outright, on the grounds
/// that *half-rendered Markdown is worse than none*. That objection is
/// correct, and it is sharpest while a reply is streaming: at some point the
/// buffer genuinely reads `**Equip`, and a greedy parser will either swallow
/// the rest of the message into bold or drop the characters entirely.
///
/// So the rule here is: **an unterminated construct renders as the literal
/// text the model sent.** Never guess a closing delimiter, never consume to end
/// of input. That is what makes it safe to run this on every frame of a
/// streaming reply, and it is what `markdown_test.dart` spends most of its
/// assertions on.
///
/// Deliberately NOT supported: raw HTML, reference links, footnotes, nested
/// blockquotes, setext headings, and lists nested more than one level. Each is
/// rare in chat output and each is a place to get subtly wrong.
library;

// ---------------------------------------------------------------------------
// Inline
// ---------------------------------------------------------------------------

/// A run of text with uniform styling.
class MdSpan {
  const MdSpan(
    this.text, {
    this.bold = false,
    this.italic = false,
    this.code = false,
    this.strike = false,
    this.link,
  });

  final String text;
  final bool bold;
  final bool italic;
  final bool code;
  final bool strike;

  /// Target of a `[label](target)`. The label is [text].
  final String? link;

  MdSpan merge({
    bool? bold,
    bool? italic,
    bool? strike,
    String? link,
  }) =>
      MdSpan(
        text,
        bold: bold ?? this.bold,
        italic: italic ?? this.italic,
        code: code,
        strike: strike ?? this.strike,
        link: link ?? this.link,
      );

  @override
  String toString() => 'MdSpan("$text"'
      '${bold ? ' b' : ''}${italic ? ' i' : ''}'
      '${code ? ' c' : ''}${strike ? ' s' : ''}'
      '${link != null ? ' -> $link' : ''})';

  @override
  bool operator ==(Object other) =>
      other is MdSpan &&
      other.text == text &&
      other.bold == bold &&
      other.italic == italic &&
      other.code == code &&
      other.strike == strike &&
      other.link == link;

  @override
  int get hashCode => Object.hash(text, bold, italic, code, strike, link);
}

/// Parses emphasis, code spans, strikethrough and links out of one line.
List<MdSpan> parseInline(String text) {
  final spans = <MdSpan>[];
  final buffer = StringBuffer();

  void flush() {
    if (buffer.isEmpty) return;
    spans.add(MdSpan(buffer.toString()));
    buffer.clear();
  }

  var i = 0;
  while (i < text.length) {
    final ch = text[i];

    // A backslash escape is the only way to get a literal delimiter through.
    if (ch == r'\' && i + 1 < text.length && _isPunctuation(text[i + 1])) {
      buffer.write(text[i + 1]);
      i += 2;
      continue;
    }

    // Code spans win over everything: `**not bold**` inside backticks is
    // literal, which is exactly how a model quotes syntax at you.
    if (ch == '`') {
      final fence = _runLength(text, i, '`');
      final close = text.indexOf('`' * fence, i + fence);
      if (close > 0) {
        flush();
        spans.add(MdSpan(text.substring(i + fence, close), code: true));
        i = close + fence;
        continue;
      }
      // No closer: literal backtick, not "code to end of message".
      buffer.write(ch);
      i++;
      continue;
    }

    if (ch == '[') {
      final link = _matchLink(text, i);
      if (link != null) {
        flush();
        for (final span in parseInline(link.label)) {
          spans.add(span.merge(link: link.target));
        }
        i = link.end;
        continue;
      }
      buffer.write(ch);
      i++;
      continue;
    }

    if (ch == '~' && _runLength(text, i, '~') >= 2) {
      final inner = _opensEmphasis(text, i, 2)
          ? _matchDelimited(text, i, '~~')
          : null;
      if (inner != null) {
        flush();
        for (final span in parseInline(inner.content)) {
          spans.add(span.merge(strike: true));
        }
        i = inner.end;
        continue;
      }
      buffer.write(ch);
      i++;
      continue;
    }

    if (ch == '*' || ch == '_') {
      // Intraword underscores are not emphasis. Without this, every
      // `backend_id` and `snake_case` a model mentions in prose loses its
      // underscores and turns half the sentence italic. Asterisks get no such
      // rule because they do not occur inside identifiers.
      if (ch == '_' && i > 0 && _isWordChar(text[i - 1])) {
        buffer.write(ch);
        i++;
        continue;
      }
      final run = _runLength(text, i, ch);
      // Three is bold+italic, two is bold, one is italic. Longer runs are
      // decoration ("***" as a rule) and were handled at block level.
      final marker = ch * (run >= 3 ? 3 : run == 2 ? 2 : 1);
      final inner = _opensEmphasis(text, i, marker.length)
          ? _matchDelimited(text, i, marker)
          : null;
      if (inner != null && inner.content.isNotEmpty) {
        flush();
        final bold = marker.length >= 2;
        final italic = marker.length == 1 || marker.length == 3;
        for (final span in parseInline(inner.content)) {
          spans.add(span.merge(
            bold: bold ? true : null,
            italic: italic ? true : null,
          ));
        }
        i = inner.end;
        continue;
      }
      // Unterminated. `2 * 3 * 4` and a mid-stream `**Equip` both land here
      // and stay exactly as the model wrote them.
      buffer.write(ch);
      i++;
      continue;
    }

    buffer.write(ch);
    i++;
  }

  flush();
  return spans;
}

/// CommonMark's left-flanking rule, reduced to the part that matters here: a
/// delimiter followed by whitespace does not open emphasis.
///
/// This is what keeps `2 * 3 * 4` as arithmetic instead of italicising the 3,
/// and it matters because models write arithmetic, footnote stars and ASCII
/// separators in ordinary prose.
bool _opensEmphasis(String text, int start, int markerLength) {
  final after = start + markerLength;
  if (after >= text.length) return false;
  return !_isSpace(text[after]);
}

bool _isSpace(String ch) => ch == ' ' || ch == '\t' || ch == '\n';

int _runLength(String text, int start, String ch) {
  var n = 0;
  while (start + n < text.length && text[start + n] == ch) {
    n++;
  }
  return n;
}

bool _isPunctuation(String ch) => r'\`*_{}[]()#+-.!~|>'.contains(ch);

bool _isWordChar(String ch) {
  final c = ch.codeUnitAt(0);
  return (c >= 48 && c <= 57) || // 0-9
      (c >= 65 && c <= 90) || // A-Z
      (c >= 97 && c <= 122) || // a-z
      c == 95; // _
}

class _Delimited {
  const _Delimited(this.content, this.end);
  final String content;
  final int end;
}

/// Finds the matching closer for [marker] starting at [start].
///
/// Returns null when there isn't one — the caller then emits the delimiter as
/// literal text. Never scans past a newline, so an unclosed `*` cannot make
/// the rest of a reply italic.
_Delimited? _matchDelimited(String text, int start, String marker) {
  final from = start + marker.length;
  if (from >= text.length) return null;
  var i = from;
  while (i < text.length) {
    if (text[i] == '\n') return null;
    if (text[i] == r'\') {
      i += 2;
      continue;
    }
    if (text.startsWith(marker, i)) {
      // Avoid matching the opener of a longer run as its own closer.
      if (i == from) return null;
      // Right-flanking: a delimiter preceded by whitespace does not close.
      // Without this, `a *b * c*` ends the emphasis at the middle star.
      if (!_isSpace(text[i - 1])) {
        return _Delimited(text.substring(from, i), i + marker.length);
      }
    }
    i++;
  }
  return null;
}

class _Link {
  const _Link(this.label, this.target, this.end);
  final String label;
  final String target;
  final int end;
}

_Link? _matchLink(String text, int start) {
  var depth = 0;
  var i = start;
  while (i < text.length) {
    final ch = text[i];
    if (ch == '\n') return null;
    if (ch == r'\') {
      i += 2;
      continue;
    }
    if (ch == '[') depth++;
    if (ch == ']') {
      depth--;
      if (depth == 0) break;
    }
    i++;
  }
  if (i >= text.length || depth != 0) return null;
  final labelEnd = i;
  if (labelEnd + 1 >= text.length || text[labelEnd + 1] != '(') return null;
  final close = text.indexOf(')', labelEnd + 2);
  if (close < 0) return null;
  final target = text.substring(labelEnd + 2, close).trim();
  if (target.contains('\n')) return null;
  return _Link(text.substring(start + 1, labelEnd), target, close + 1);
}

// ---------------------------------------------------------------------------
// Blocks
// ---------------------------------------------------------------------------

abstract class MdBlock {
  const MdBlock();
}

class MdParagraph extends MdBlock {
  const MdParagraph(this.spans);
  final List<MdSpan> spans;
}

class MdHeading extends MdBlock {
  const MdHeading(this.level, this.spans);
  final int level;
  final List<MdSpan> spans;
}

/// A fenced code block.
///
/// [closed] records whether the model actually emitted the closing fence. It
/// is false for the entire time a code block is streaming, and the renderer
/// uses it to hold back the copy button until there is something whole to
/// copy.
class MdCode extends MdBlock {
  const MdCode(this.code, {this.language, this.closed = true});
  final String code;
  final String? language;
  final bool closed;
}

class MdListItem {
  const MdListItem(this.spans, {this.marker, this.indent = 0});
  final List<MdSpan> spans;

  /// "1." / "2." for ordered lists, null for bulleted ones.
  final String? marker;
  final int indent;
}

class MdList extends MdBlock {
  const MdList(this.items, {this.ordered = false});
  final List<MdListItem> items;
  final bool ordered;
}

class MdQuote extends MdBlock {
  const MdQuote(this.lines);
  final List<List<MdSpan>> lines;
}

class MdRule extends MdBlock {
  const MdRule();
}

class MdTable extends MdBlock {
  const MdTable(this.header, this.rows);
  final List<List<MdSpan>> header;
  final List<List<List<MdSpan>>> rows;
}

final _headingPattern = RegExp(r'^(#{1,6})\s+(.*)$');
final _rulePattern = RegExp(r'^ {0,3}([-*_])( *\1){2,} *$');
final _bulletPattern = RegExp(r'^( *)([-*+])\s+(.*)$');
final _orderedPattern = RegExp(r'^( *)(\d{1,9})[.)]\s+(.*)$');
final _quotePattern = RegExp(r'^ {0,3}> ?(.*)$');
final _fencePattern = RegExp(r'^ {0,3}(`{3,}|~{3,})\s*(\S*)\s*$');
final _tableDivider = RegExp(r'^\s*\|?\s*:?-{1,}:?\s*(\|\s*:?-{1,}:?\s*)+\|?\s*$');

/// Splits [source] into renderable blocks.
List<MdBlock> parseMarkdown(String source) {
  final lines = source.replaceAll('\r\n', '\n').split('\n');
  final blocks = <MdBlock>[];
  final paragraph = <String>[];

  void flushParagraph() {
    if (paragraph.isEmpty) return;
    // Single newlines are kept as line breaks. Standard Markdown collapses
    // them, but chat models use them as real breaks and collapsing turns a
    // stanza of short lines into a wall of text.
    blocks.add(MdParagraph(parseInline(paragraph.join('\n'))));
    paragraph.clear();
  }

  var i = 0;
  while (i < lines.length) {
    final line = lines[i];

    final fence = _fencePattern.firstMatch(line);
    if (fence != null) {
      flushParagraph();
      final marker = fence.group(1)!;
      final language = fence.group(2);
      final body = <String>[];
      var closed = false;
      i++;
      while (i < lines.length) {
        if (lines[i].trimRight().startsWith(marker) &&
            lines[i].trim().replaceAll(marker[0], '').isEmpty) {
          closed = true;
          i++;
          break;
        }
        body.add(lines[i]);
        i++;
      }
      blocks.add(MdCode(
        body.join('\n'),
        language: (language == null || language.isEmpty) ? null : language,
        closed: closed,
      ));
      continue;
    }

    if (line.trim().isEmpty) {
      flushParagraph();
      i++;
      continue;
    }

    if (_rulePattern.hasMatch(line)) {
      flushParagraph();
      blocks.add(const MdRule());
      i++;
      continue;
    }

    final heading = _headingPattern.firstMatch(line);
    if (heading != null) {
      flushParagraph();
      blocks.add(MdHeading(
        heading.group(1)!.length,
        parseInline(heading.group(2)!.trim()),
      ));
      i++;
      continue;
    }

    // A table needs its divider on the very next line; without one this is
    // just a paragraph that happens to contain pipes.
    if (line.contains('|') &&
        i + 1 < lines.length &&
        _tableDivider.hasMatch(lines[i + 1])) {
      flushParagraph();
      final header = _splitRow(line);
      final rows = <List<List<MdSpan>>>[];
      i += 2;
      while (i < lines.length &&
          lines[i].contains('|') &&
          lines[i].trim().isNotEmpty) {
        rows.add(_splitRow(lines[i]));
        i++;
      }
      blocks.add(MdTable(header, rows));
      continue;
    }

    if (_quotePattern.hasMatch(line)) {
      flushParagraph();
      final quoted = <List<MdSpan>>[];
      while (i < lines.length) {
        final match = _quotePattern.firstMatch(lines[i]);
        if (match == null) break;
        quoted.add(parseInline(match.group(1)!));
        i++;
      }
      blocks.add(MdQuote(quoted));
      continue;
    }

    if (_bulletPattern.hasMatch(line) || _orderedPattern.hasMatch(line)) {
      flushParagraph();
      final ordered = _orderedPattern.hasMatch(line);
      final items = <MdListItem>[];
      while (i < lines.length) {
        final bullet = _bulletPattern.firstMatch(lines[i]);
        final numbered = _orderedPattern.firstMatch(lines[i]);
        final match = ordered ? numbered : bullet;
        if (match == null) {
          // A plain line directly under an item is its continuation.
          if (items.isNotEmpty &&
              lines[i].startsWith('  ') &&
              lines[i].trim().isNotEmpty) {
            final last = items.removeLast();
            items.add(MdListItem(
              [...last.spans, const MdSpan('\n'), ...parseInline(lines[i].trim())],
              marker: last.marker,
              indent: last.indent,
            ));
            i++;
            continue;
          }
          break;
        }
        items.add(MdListItem(
          parseInline(match.group(3)!),
          marker: ordered ? '${match.group(2)}.' : null,
          // One level of nesting; deeper indents flatten rather than misalign.
          indent: (match.group(1)!.length ~/ 2).clamp(0, 1),
        ));
        i++;
      }
      blocks.add(MdList(items, ordered: ordered));
      continue;
    }

    paragraph.add(line);
    i++;
  }

  flushParagraph();
  return blocks;
}

List<List<MdSpan>> _splitRow(String line) {
  var trimmed = line.trim();
  if (trimmed.startsWith('|')) trimmed = trimmed.substring(1);
  if (trimmed.endsWith('|')) trimmed = trimmed.substring(0, trimmed.length - 1);
  return [
    for (final cell in trimmed.split('|')) parseInline(cell.trim()),
  ];
}

/// True when [text] contains nothing this parser would style.
///
/// Lets the renderer keep the cheap single-Text path for the common case — a
/// short reply with no formatting at all.
bool hasMarkdown(String text) {
  for (final ch in const ['*', '_', '`', '#', '>', '|', '[', '~']) {
    if (text.contains(ch)) return true;
  }
  return RegExp(r'^\s*(\d{1,9}[.)]|[-+])\s', multiLine: true).hasMatch(text);
}
