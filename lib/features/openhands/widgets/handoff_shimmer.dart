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
    return ListView(
      physics: const NeverScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 20),
      children: [
        Align(
          alignment: Alignment.centerRight,
          child: HandoffShimmerBox(width: 190, height: 42, radius: 16),
        ),
        const SizedBox(height: 18),
        HandoffShimmerBox(width: 210, height: 10, radius: 5),
        const SizedBox(height: 8),
        HandoffShimmerBox(width: 280, height: 10, radius: 5),
        const SizedBox(height: 8),
        HandoffShimmerBox(width: 140, height: 10, radius: 5),
        const SizedBox(height: 18),
        Align(
          alignment: Alignment.centerRight,
          child: HandoffShimmerBox(width: 150, height: 36, radius: 16),
        ),
        const SizedBox(height: 18),
        HandoffShimmerBox(width: 250, height: 10, radius: 5),
        const SizedBox(height: 8),
        HandoffShimmerBox(width: 180, height: 10, radius: 5),
      ],
    );
  }
}
