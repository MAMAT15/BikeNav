import 'package:flutter/material.dart';

import '../services/mta_line_colors.dart';
import '../services/mta_subway_service.dart';
import '../theme/app_theme.dart';

/// Legend for a trip that uses trains: the bike ride (blue) and each train in
/// its own line color.
class RouteLegend extends StatelessWidget {
  final List<MtaTrainLeg> legs;

  const RouteLegend({super.key, required this.legs});

  @override
  Widget build(BuildContext context) {
    final labelStyle = Theme.of(context).textTheme.labelSmall;
    Widget swatch(Color color, String label) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 20,
          height: 4,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        const SizedBox(width: 6),
        Text(label, style: labelStyle),
      ],
    );

    return Wrap(
      spacing: 16,
      runSpacing: 4,
      children: [
        swatch(AppColors.blue, 'Bike'),
        for (var index = 0; index < legs.length; index++)
          swatch(legColor(legs, index), '${legs[index].route} train'),
      ],
    );
  }
}
