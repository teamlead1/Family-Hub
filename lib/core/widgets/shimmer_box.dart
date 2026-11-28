import 'package:flutter/material.dart';

/// Lightweight pure-Flutter animated shimmer placeholder.
class ShimmerBox extends StatefulWidget {
  const ShimmerBox({
    super.key,
    this.width = double.infinity,
    required this.height,
    this.borderRadius = 12,
  });

  final double width;
  final double height;
  final double borderRadius;

  @override
  State<ShimmerBox> createState() => _ShimmerBoxState();
}

class _ShimmerBoxState extends State<ShimmerBox>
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
    final base = scheme.surfaceContainerHigh;
    final highlight = scheme.surfaceContainerHighest;

    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final slide = _controller.value * 2 - 0.5;
        return Container(
          width: widget.width,
          height: widget.height,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(widget.borderRadius),
            gradient: LinearGradient(
              begin: Alignment(slide - 0.6, -0.2),
              end: Alignment(slide + 0.6, 0.2),
              colors: [base, highlight, base],
            ),
          ),
        );
      },
    );
  }
}

/// Skeleton placeholder for ChatsTab while loading.
class ChatsSkeletonView extends StatelessWidget {
  const ChatsSkeletonView({super.key});

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: [
        const ShimmerBox(height: 84, borderRadius: 18),
        const SizedBox(height: 20),
        const ShimmerBox(width: 140, height: 14, borderRadius: 6),
        const SizedBox(height: 12),
        for (var i = 0; i < 4; i++) ...[
          const ShimmerBox(height: 72, borderRadius: 16),
          const SizedBox(height: 8),
        ],
      ],
    );
  }
}

/// Skeleton placeholder for ListsTab while loading.
class ListsSkeletonView extends StatelessWidget {
  const ListsSkeletonView({super.key});

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          children: const [
            ShimmerBox(width: 96, height: 34, borderRadius: 20),
            SizedBox(width: 8),
            ShimmerBox(width: 84, height: 34, borderRadius: 20),
          ],
        ),
        const SizedBox(height: 14),
        const ShimmerBox(height: 50, borderRadius: 24),
        const SizedBox(height: 16),
        for (var i = 0; i < 5; i++) ...[
          const ShimmerBox(height: 58, borderRadius: 16),
          const SizedBox(height: 8),
        ],
      ],
    );
  }
}

/// Skeleton placeholder for BoardTab while loading.
class BoardSkeletonView extends StatelessWidget {
  const BoardSkeletonView({super.key});

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          children: const [
            ShimmerBox(width: 64, height: 34, borderRadius: 20),
            SizedBox(width: 8),
            ShimmerBox(width: 76, height: 34, borderRadius: 20),
            SizedBox(width: 8),
            ShimmerBox(width: 72, height: 34, borderRadius: 20),
          ],
        ),
        const SizedBox(height: 16),
        for (var i = 0; i < 3; i++) ...[
          const ShimmerBox(height: 136, borderRadius: 16),
          const SizedBox(height: 12),
        ],
      ],
    );
  }
}
