import 'package:flutter/widgets.dart';

import '../theme/oxide_motion.dart';

/// A scrolling grid whose cells glide to their new place when a cell is added, removed or moved
/// (Material 3 motion). Each cell keeps its identity by [itemIds], so a removed cell
/// leaves at once and the cells after it glide into place.
/// Cells are laid out from the start edge, so in RTL the first cell sits at
/// the right and the order mirrors, like a platform grid. [controller] lets
/// the owner drive the scroll position (tab-grid drag auto-scroll).
class ReflowGrid extends StatelessWidget {
  final List<String> itemIds;
  final Widget Function(int index) itemBuilder;
  final int crossAxisCount;
  final double spacing;
  final double aspectRatio;
  final EdgeInsets padding;
  final ScrollController? controller;

  const ReflowGrid({
    super.key,
    required this.itemIds,
    required this.itemBuilder,
    this.crossAxisCount = 2,
    this.spacing = 12,
    this.aspectRatio = 0.78,
    this.padding = EdgeInsets.zero,
    this.controller,
  });

  @override
  Widget build(BuildContext context) {
    final rtl = Directionality.maybeOf(context) == TextDirection.rtl;
    // padding is physical; the start inset is its right side in RTL.
    final startPad = rtl ? padding.right : padding.left;
    return LayoutBuilder(
      builder: (context, constraints) {
        final inner = constraints.maxWidth - padding.horizontal;
        final cellWidth =
            (inner - spacing * (crossAxisCount - 1)) / crossAxisCount;
        final cellHeight = cellWidth / aspectRatio;
        final rows = (itemIds.length / crossAxisCount).ceil();
        final height = rows == 0
            ? 0.0
            : rows * cellHeight + (rows - 1) * spacing + padding.vertical;
        return SingleChildScrollView(
          controller: controller,
          child: SizedBox(
            width: constraints.maxWidth,
            height: height,
            child: Stack(
              children: [
                for (var i = 0; i < itemIds.length; i++)
                  AnimatedPositionedDirectional(
                    key: ValueKey('reflow_${itemIds[i]}'),
                    duration: OxideMotion.dIn(
                      context,
                      const Duration(milliseconds: 280),
                    ),
                    curve: Curves.easeOutCubic,
                    start:
                        startPad + (i % crossAxisCount) * (cellWidth + spacing),
                    top:
                        padding.top +
                        (i ~/ crossAxisCount) * (cellHeight + spacing),
                    width: cellWidth,
                    height: cellHeight,
                    child: itemBuilder(i),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}
