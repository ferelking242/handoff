import 'package:flutter/material.dart';

class HandoffShimmerBox extends StatefulWidget {
  const HandoffShimmerBox({
    super.key,
    required this.width,
    required this.height,
    this.radius = 6,
    this.baseColor,
    this.highlightColor,
  });

  final double width;
  final double height;
  final double radius;
  final Color? baseColor;
  final Color? highlightColor;

  @override
  State<HandoffShimmerBox> createState() => _HandoffShimmerBoxState();
}

class _HandoffShimmerBoxState extends State<HandoffShimmerBox>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1300),
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final base = widget.baseColor ?? scheme.onSurface.withValues(alpha: 0.08);
    final highlight =
        widget.highlightColor ?? scheme.onSurface.withValues(alpha: 0.20);
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        final slide = _controller.value * 3 - 1.5;
        return Container(
          width: widget.width,
          height: widget.height,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(widget.radius),
            gradient: LinearGradient(
              begin: Alignment(slide - 1, 0),
              end: Alignment(slide + 1, 0),
              colors: [base, highlight, base],
              stops: const [0.1, 0.5, 0.9],
            ),
          ),
        );
      },
    );
  }
}

class HandoffShimmer extends StatefulWidget {
  const HandoffShimmer({super.key, required this.child});

  final Widget child;

  @override
  State<HandoffShimmer> createState() => _HandoffShimmerState();
}

class _HandoffShimmerState extends State<HandoffShimmer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1300),
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        final slide = _controller.value * 3 - 1.5;
        return ShaderMask(
          blendMode: BlendMode.srcATop,
          shaderCallback: (bounds) => LinearGradient(
            begin: Alignment(slide - 1, 0),
            end: Alignment(slide + 1, 0),
            colors: [
              scheme.onSurface.withValues(alpha: 0.35),
              scheme.onSurface,
              scheme.onSurface.withValues(alpha: 0.35),
            ],
            stops: const [0.1, 0.5, 0.9],
          ).createShader(bounds),
          child: child,
        );
      },
      child: widget.child,
    );
  }
}

class HandoffConversationSkeleton extends StatelessWidget {
  const HandoffConversationSkeleton({super.key, this.rows = 6});

  final int rows;

  @override
  Widget build(BuildContext context) {
    return ListView(
      physics: const NeverScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      children: [
        for (var i = 0; i < rows; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Row(
              children: [
                const HandoffShimmerBox(width: 9, height: 9, radius: 5),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      HandoffShimmerBox(
                        width: 150 + (i % 3) * 38,
                        height: 11,
                        radius: 5,
                      ),
                      const SizedBox(height: 6),
                      HandoffShimmerBox(
                        width: 90 + (i % 4) * 30,
                        height: 8,
                        radius: 4,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class HandoffTimelineSkeleton extends StatelessWidget {
  const HandoffTimelineSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final rows = (constraints.maxHeight / 92).ceil().clamp(6, 16);
        return ListView.builder(
          physics: const NeverScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 24),
          itemCount: rows,
          itemBuilder: (context, index) => _SkeletonRow(index: index),
        );
      },
    );
  }
}

class _SkeletonRow extends StatelessWidget {
  const _SkeletonRow({required this.index});

  final int index;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final width = MediaQuery.sizeOf(context).width - 32;
    final variant = index % 5;
    if (variant == 0) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: Align(
          alignment: Alignment.centerRight,
          child: HandoffShimmerBox(
            width: width * (index.isEven ? 0.62 : 0.74),
            height: index.isEven ? 42 : 54,
            radius: 18,
          ),
        ),
      );
    }
    if (variant == 2 || variant == 4) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: Container(
          padding: const EdgeInsets.fromLTRB(12, 11, 12, 12),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHighest.withValues(alpha: 0.38),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const HandoffShimmerBox(width: 15, height: 15, radius: 7),
                  const SizedBox(width: 8),
                  HandoffShimmerBox(
                    width: width * (variant == 2 ? 0.46 : 0.34),
                    height: 10,
                    radius: 5,
                  ),
                  const Spacer(),
                  const HandoffShimmerBox(width: 30, height: 8, radius: 4),
                ],
              ),
              const SizedBox(height: 10),
              HandoffShimmerBox(
                width: width * 0.82,
                height: 8,
                radius: 4,
                baseColor: scheme.onSurface.withValues(alpha: 0.06),
              ),
              const SizedBox(height: 7),
              HandoffShimmerBox(
                width: width * (variant == 2 ? 0.58 : 0.72),
                height: 8,
                radius: 4,
                baseColor: scheme.onSurface.withValues(alpha: 0.06),
              ),
            ],
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          HandoffShimmerBox(
            width: width * (index.isEven ? 0.92 : 0.78),
            height: 10,
            radius: 5,
          ),
          const SizedBox(height: 8),
          HandoffShimmerBox(
            width: width * (index.isEven ? 0.84 : 0.66),
            height: 10,
            radius: 5,
          ),
          if (index % 3 == 1) ...[
            const SizedBox(height: 8),
            HandoffShimmerBox(width: width * 0.54, height: 10, radius: 5),
          ],
        ],
      ),
    );
  }
}
