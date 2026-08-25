import 'package:flutter_test/flutter_test.dart';
import 'package:miniclosedai_mobile/models/markdown.dart';

/// The parser's contract, in one line: **an unterminated construct renders as
/// the literal text the model sent.** Most of this file exists to pin that
/// down, because the failure it prevents — a half-arrived `**` swallowing the
/// rest of a streaming reply — is exactly why this bubble refused Markdown for
/// so long.
void main() {
  String plain(List<MdSpan> spans) => spans.map((s) => s.text).join();

  List<MdSpan> inline(String s) => parseInline(s);

  group('emphasis', () {
    test('bold, italic and both', () {
      expect(inline('**b**'), const [MdSpan('b', bold: true)]);
      expect(inline('*i*'), const [MdSpan('i', italic: true)]);
      expect(inline('***x***'),
          const [MdSpan('x', bold: true, italic: true)]);
    });

    test('keeps surrounding text', () {
      final spans = inline('a **b** c');
      expect(spans.length, 3);
      expect(spans[1], const MdSpan('b', bold: true));
      expect(plain(spans), 'a b c');
    });

    test('strikethrough', () {
      expect(inline('~~gone~~'), const [MdSpan('gone', strike: true)]);
    });
  });

  group('tolerance — the streaming contract', () {
    test('an unterminated bold stays literal', () {
      // This is the exact mid-stream state of "**Equipos**".
      final spans = inline('1. **Equip');
      expect(plain(spans), '1. **Equip');
      expect(spans.every((s) => !s.bold), isTrue);
    });

    test('an unterminated code span stays literal', () {
      expect(plain(inline('run `flutter analy')), 'run `flutter analy');
      expect(inline('run `flutter analy').every((s) => !s.code), isTrue);
    });

    test('emphasis never crosses a newline', () {
      // Otherwise one stray asterisk italicises everything after it.
      final spans = inline('a * b\nc * d');
      expect(plain(spans), 'a * b\nc * d');
      expect(spans.every((s) => !s.italic), isTrue);
    });

    test('arithmetic is not emphasis', () {
      expect(plain(inline('2 * 3 * 4')), '2 * 3 * 4');
    });

    test('every prefix of a reply parses without throwing', () {
      const reply = '## Equipos\n\n'
          '1. **Bombas**: `P-015013`\n'
          '2. *Tanques* con ~~fugas~~\n\n'
          '```json\n{"tag": "FIC-04A"}\n```\n';
      for (var i = 0; i <= reply.length; i++) {
        expect(() => parseMarkdown(reply.substring(0, i)), returnsNormally,
            reason: 'failed at prefix length $i');
      }
    });
  });

  group('code spans', () {
    test('protect the markup inside them', () {
      // A model explaining syntax writes this constantly.
      final spans = inline('use `**bold**` for bold');
      expect(spans[1], const MdSpan('**bold**', code: true));
    });

    test('a backslash escapes a delimiter', () {
      expect(plain(inline(r'literal \*stars\*')), 'literal *stars*');
    });
  });

  group('identifiers in prose', () {
    test('intraword underscores survive', () {
      // Without the intraword rule this renders as "backendid" in italics,
      // which silently changes a field name the reader may be about to type.
      expect(plain(inline('set backend_id and base_url')),
          'set backend_id and base_url');
      expect(inline('set backend_id and base_url').every((s) => !s.italic),
          isTrue);
    });

    test('but real underscore emphasis still works', () {
      expect(inline('_hi_'), const [MdSpan('hi', italic: true)]);
      expect(inline('a _b_ c')[1], const MdSpan('b', italic: true));
    });
  });

  group('links', () {
    test('label is styled and target captured', () {
      final spans = inline('see [docs](https://x.invalid/a)');
      expect(spans.last.text, 'docs');
      expect(spans.last.link, 'https://x.invalid/a');
    });

    test('an unclosed link stays literal', () {
      expect(plain(inline('[docs](https://x')), '[docs](https://x');
      expect(plain(inline('[docs')), '[docs');
    });
  });

  group('blocks', () {
    test('headings', () {
      final blocks = parseMarkdown('## Equipos');
      expect(blocks.single, isA<MdHeading>());
      expect((blocks.single as MdHeading).level, 2);
    });

    test('an ordered list keeps its numbers', () {
      final blocks = parseMarkdown('1. one\n2. two\n3. three');
      final list = blocks.single as MdList;
      expect(list.ordered, isTrue);
      expect(list.items.map((i) => i.marker).toList(), ['1.', '2.', '3.']);
      expect(plain(list.items.first.spans), 'one');
    });

    test('a bulleted list', () {
      final list = parseMarkdown('- a\n- b').single as MdList;
      expect(list.ordered, isFalse);
      expect(list.items.length, 2);
    });

    test('a fenced code block keeps its language and exact body', () {
      final code = parseMarkdown('```dart\nvoid main() {}\n```').single
          as MdCode;
      expect(code.language, 'dart');
      expect(code.code, 'void main() {}');
      expect(code.closed, isTrue);
    });

    test('an unclosed fence is still a code block, flagged open', () {
      // True for the whole time a code block is streaming. The renderer holds
      // back the copy button on this flag.
      final code = parseMarkdown('```py\nx = 1').single as MdCode;
      expect(code.code, 'x = 1');
      expect(code.closed, isFalse);
    });

    test('blockquote and rule', () {
      expect(parseMarkdown('> quoted').single, isA<MdQuote>());
      expect(parseMarkdown('---').single, isA<MdRule>());
    });

    test('newlines inside a paragraph are kept as breaks', () {
      // Collapsing them turns a stanza of short lines into a wall of text.
      final para = parseMarkdown('line one\nline two').single as MdParagraph;
      expect(plain(para.spans), 'line one\nline two');
    });

    test('a blank line separates paragraphs', () {
      expect(parseMarkdown('a\n\nb').length, 2);
    });
  });

  group('tables', () {
    test('header and rows split on pipes', () {
      final table = parseMarkdown(
        '| tag | class |\n|---|---|\n| P-015013 | pump |\n',
      ).single as MdTable;
      expect(table.header.map(plain).toList(), ['tag', 'class']);
      expect(table.rows.single.map(plain).toList(), ['P-015013', 'pump']);
    });

    test('pipes without a divider row are just a paragraph', () {
      expect(parseMarkdown('a | b | c').single, isA<MdParagraph>());
    });
  });

  group('hasMarkdown', () {
    test('is false for an ordinary sentence', () {
      expect(hasMarkdown('Yo! The sky and my energy levels.'), isFalse);
    });

    test('is true for anything worth parsing', () {
      expect(hasMarkdown('**b**'), isTrue);
      expect(hasMarkdown('1. one'), isTrue);
      expect(hasMarkdown('- one'), isTrue);
      expect(hasMarkdown('# h'), isTrue);
    });
  });
}
