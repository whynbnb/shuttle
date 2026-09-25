import 'package:flutter/material.dart';

class BrandMark extends StatelessWidget {
  final double size;
  const BrandMark({super.key, this.size = 28});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: scheme.primaryContainer,
        borderRadius: BorderRadius.circular(size * 0.22),
      ),
      child: Icon(
        Icons.rocket_launch_outlined,
        color: scheme.onPrimaryContainer,
        size: size * 0.6,
      ),
    );
  }
}
