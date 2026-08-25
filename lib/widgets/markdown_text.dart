import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/markdown.dart';
import '../theme/app_theme.dart';

/// Renders the Markdown subset produced by [parseMarkdown].
///
/// Selection is handled by one [SelectionArea] around the whole message rather
/// than per-block [SelectableText]s, so a drag can still cross a heading, a
/// list and a code block in one go — which the previous single-Text bubble
/// allowed and which it would be a regression to lose.
///
/// Links are styled but **not tappable**. Opening a URL would mean a launcher
/// dependency and, more to the point, following a link that a language model
/// composed. The text is selectable, so a genuinely wanted URL can still be
/// copied.
class MarkdownText extends StatelessWidget {
  const MarkdownText({
    super.key,
    required this.text,
    this.style,
    this.textAlign,
  });

  final String text;
  final TextStyle? style;
  final TextAlign? textAlign;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final base = style ?? theme.textTheme.bodyMedium ?? const TextStyle();

    // Nothing to format: keep the cheap path rather than running the parser on
    // every frame of a streaming reply that turns out to be a plain sentence.
    if (!hasMarkdown(text)) {
      return SelectionArea(
        child: Text(text, style: base, textAlign: textAlign),
      );
    }

    final blocks = parseMarkdown(text);
    return SelectionArea(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < blocks.length; i++)
            Padding(
              padding: EdgeInsets.only(top: i == 0 ? 0 : _gapBefore(blocks[i])),
              child: _block(context, blocks[i], base),
            ),
        ],
      ),
    );
  }

  static double _gapBefore(MdBlock block) {
    if (block is MdHeading) return 12;
    if (block is MdCode || block is MdTable || block is MdQuote) return 10;
    return 8;
  }

  Widget _block(BuildContext context, MdBlock block, TextStyle base) {
    if (block is MdParagraph) {
      return Text.rich(
        _spans(context, block.spans, base),
        style: base,
        textAlign: textAlign,
      );
    }
    if (block is MdHeading) {
      // Chat headings are structure, not typography — a model writing "## Step
      // 2" wants a label, so these stay close to body size and lean on weight.
      const scale = [1.35, 1.22, 1.12, 1.05, 1.0, 1.0];
      final size = (base.fontSize ?? 14) * scale[block.level - 1];
      return Text.rich(
        _spans(context, block.spans, base),
        style: base.copyWith(fontSize: size, fontWeight: FontWeight.w700),
        textAlign: textAlign,
      );
    }
    if (block is MdCode) return _CodeBlock(block: block, base: base);
    if (block is MdRule) {
      return Divider(
        height: 1,
        color: Theme.of(context).colorScheme.onSurface.withOpacity(0.18),
      );
    }
    if (block is MdQuote) {
      final accent =
          Theme.of(context).colorScheme.onSurface.withOpacity(0.25);
      return Container(
        padding: const EdgeInsets.only(left: 10),
        decoration: BoxDecoration(
          border: Border(left: BorderSide(color: accent, width: 3)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final line in block.lines)
              Text.rich(
                _spans(context, line, base),
                style: base.copyWith(fontStyle: FontStyle.italic),
              ),
          ],
        ),
      );
    }
    if (block is MdList) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final item in block.items)
            Padding(
              padding: EdgeInsets.only(
                left: 2.0 + item.indent * 16,
                bottom: 3,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: block.ordered ? 26 : 16,
                    child: Text(
                      item.marker ?? (item.indent > 0 ? '◦' : '•'),
                      style: base.copyWith(
                        color: Theme.of(context)
                            .colorScheme
                            .onSurface
                            .withOpacity(0.65),
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text.rich(
                      _spans(context, item.spans, base),
                      style: base,
                    ),
                  ),
                ],
              ),
            ),
        ],
      );
    }
    if (block is MdTable) return _Table(block: block, base: base);
    return const SizedBox.shrink();
  }

  TextSpan _spans(
    BuildContext context,
    List<MdSpan> spans,
    TextStyle base,
  ) {
    final scheme = Theme.of(context).colorScheme;
    return TextSpan(
      children: [
        for (final span in spans)
          TextSpan(
            text: span.text,
            style: base.copyWith(
              fontWeight: span.bold ? FontWeight.w700 : null,
              fontStyle: span.italic ? FontStyle.italic : null,
              decoration: span.strike
                  ? TextDecoration.lineThrough
                  : (span.link != null ? TextDecoration.underline : null),
              fontFamily: span.code ? 'monospace' : null,
              fontSize: span.code ? (base.fontSize ?? 14) * 0.92 : null,
              backgroundColor:
                  span.code ? scheme.onSurface.withOpacity(0.10) : null,
              color: span.link != null ? scheme.primary : null,
            ),
          ),
      ],
    );
  }
}

class _CodeBlock extends StatelessWidget {
  const _CodeBlock({required this.block, required this.base});

  final MdCode block;
  final TextStyle base;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final mono = base.copyWith(
      fontFamily: 'monospace',
      fontSize: (base.fontSize ?? 14) * 0.9,
      height: 1.35,
    );

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: theme.colorScheme.onSurface.withOpacity(0.07),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (block.language != null || block.closed)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 5, 4, 0),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      block.language ?? '',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurface.withOpacity(0.55),
                      ),
                    ),
                  ),
                  // Held back until the closing fence arrives — copying half a
                  // function while it is still streaming is a trap.
                  if (block.closed)
                    InkWell(
                      borderRadius: BorderRadius.circular(6),
                      onTap: () async {
                        await Clipboard.setData(
                            ClipboardData(text: block.code));
                        if (!context.mounted) return;
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('Code copied')),
                        );
                      },
                      child: Padding(
                        padding: const EdgeInsets.all(6),
                        child: Icon(
                          Icons.copy_all_outlined,
                          size: 15,
                          color:
                              theme.colorScheme.onSurface.withOpacity(0.6),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          // Code must not wrap — a wrapped line changes what the code says.
          // It scrolls inside its own box so the bubble never widens.
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(10, 4, 10, 10),
            child: Text(block.code, style: mono),
          ),
        ],
      ),
    );
  }
}

class _Table extends StatelessWidget {
  const _Table({required this.block, required this.base});

  final MdTable block;
  final TextStyle base;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final border = theme.colorScheme.onSurface.withOpacity(0.15);

    Widget cell(List<MdSpan> spans, {bool header = false}) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          child: MarkdownText(
            // Cells are inline-only; re-rendering through MarkdownText keeps
            // one styling path instead of a second copy of the span mapper.
            text: spans.map((s) => s.text).join(),
            style: header ? base.copyWith(fontWeight: FontWeight.w700) : base,
          ),
        );

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Container(
        decoration: BoxDecoration(
          border: Border.all(color: border),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Table(
          defaultColumnWidth: const IntrinsicColumnWidth(),
          border: TableBorder.symmetric(inside: BorderSide(color: border)),
          children: [
            TableRow(
              decoration: BoxDecoration(color: AppTheme.panel(context)),
              children: [for (final c in block.header) cell(c, header: true)],
            ),
            for (final row in block.rows)
              TableRow(
                children: [
                  for (var i = 0; i < block.header.length; i++)
                    cell(i < row.length ? row[i] : const []),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
