import 'package:flutter/material.dart';

import 'theme.dart';

/// The approved K monogram is shared with the native icon catalogs.
class KairosWordmark extends StatelessWidget {
  const KairosWordmark({super.key});

  @override
  Widget build(BuildContext context) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ClipRRect(
            borderRadius: R.rSm,
            child: Image.asset(
              'assets/images/icon.png',
              width: 40,
              height: 40,
              cacheWidth: 120,
              excludeFromSemantics: true,
            ),
          ),
          const SizedBox(width: S.x2),
          Flexible(
            child: Text(
              'KAIROS',
              key: const ValueKey('kairos-wordmark'),
              style: F.head.copyWith(
                color: P.of(context).ink,
                fontWeight: FontWeight.w700,
                letterSpacing: 2,
              ),
            ),
          ),
        ],
      );
}
