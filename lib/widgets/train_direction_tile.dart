import 'package:flutter/material.dart';

import '../services/mta_line_colors.dart';
import '../services/mta_subway_service.dart';
import '../theme/app_theme.dart';

String formatTrainTime(DateTime time) {
  final hour = time.hour % 12 == 0 ? 12 : time.hour % 12;
  return '$hour:${time.minute.toString().padLeft(2, '0')} '
      '${time.hour < 12 ? 'AM' : 'PM'}';
}

/// One train step of the directions. Looks like the other steps when
/// collapsed; tap it to see where to get on, the stops passed, and where to
/// get off. [previousLeg] is set when this train directly follows another.
class TrainDirectionTile extends StatefulWidget {
  final MtaTrainLeg leg;
  final MtaTrainLeg? previousLeg;
  final Color color;
  final bool highlighted;

  const TrainDirectionTile({
    super.key,
    required this.leg,
    required this.color,
    this.previousLeg,
    this.highlighted = false,
  });

  @override
  State<TrainDirectionTile> createState() => _TrainDirectionTileState();
}

class _TrainDirectionTileState extends State<TrainDirectionTile> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final leg = widget.leg;
    final previous = widget.previousLeg;
    final color = widget.color;
    final wait = previous == null
        ? 0
        : leg.departure.difference(previous.arrival).inMinutes;

    return Padding(
      padding: const EdgeInsets.only(top: 5),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () => setState(() => _open = !_open),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                children: [
                  Icon(Icons.train, size: 17, color: color),
                  const SizedBox(width: 8),
                  CircleAvatar(
                    radius: 10,
                    backgroundColor: color,
                    child: Text(
                      leg.route,
                      style: TextStyle(
                        color: textColorOn(color),
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '${leg.fromStation} → ${leg.toStation}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: widget.highlighted
                            ? FontWeight.w600
                            : FontWeight.normal,
                      ),
                    ),
                  ),
                  Text(
                    '~${formatTrainTime(leg.departure)}',
                    style: Theme.of(context).textTheme.labelSmall,
                  ),
                  Icon(
                    _open ? Icons.expand_less : Icons.expand_more,
                    size: 20,
                    color: color,
                  ),
                ],
              ),
            ),
          ),
          if (_open)
            Container(
              margin: const EdgeInsets.only(top: 6, bottom: 4),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (previous != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Row(
                        children: [
                          const Icon(Icons.transfer_within_a_station, size: 18),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Transfer at ${previous.toStation}'
                              '${wait > 0 ? ' · about $wait min wait' : ''}',
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(
                      leg.headsign.isEmpty
                          ? '${leg.route} train'
                          : '${leg.route} train to ${leg.headsign}',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                  TrainLegDetails(leg: leg, color: color),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Timeline for one leg: get on, stops passed (tap to list), get off.
class TrainLegDetails extends StatefulWidget {
  final MtaTrainLeg leg;
  final Color color;

  const TrainLegDetails({super.key, required this.leg, required this.color});

  @override
  State<TrainLegDetails> createState() => _TrainLegDetailsState();
}

class _TrainLegDetailsState extends State<TrainLegDetails> {
  bool _showStops = false;

  @override
  Widget build(BuildContext context) {
    final leg = widget.leg;
    final color = widget.color;
    final stops = leg.stops;

    Widget row({
      required Widget marker,
      required Widget child,
      bool showLine = true,
    }) {
      return IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: 24,
              child: Column(
                children: [
                  marker,
                  if (showLine)
                    Expanded(child: Container(width: 4, color: color)),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Expanded(child: child),
          ],
        ),
      );
    }

    Widget dot() => Container(
      width: 16,
      height: 16,
      margin: const EdgeInsets.only(top: 2),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        shape: BoxShape.circle,
        border: Border.all(color: color, width: 4),
      ),
    );

    Widget stopLine(String label, String when) => Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
          Text(
            when,
            style: const TextStyle(fontSize: 12, color: AppColors.muted),
          ),
        ],
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.only(bottom: 8),
          child: Text(
            'Times are estimates. Check live arrivals before boarding.',
            style: TextStyle(fontSize: 12, color: AppColors.muted),
          ),
        ),
        row(
          marker: dot(),
          child: stopLine(
            'Get on at ${leg.fromStation}',
            '~${formatTrainTime(leg.departure)}',
          ),
        ),
        if (stops.isNotEmpty)
          row(
            marker: const SizedBox(height: 0),
            child: Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  InkWell(
                    onTap: () => setState(() => _showStops = !_showStops),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Row(
                        children: [
                          Text(
                            '${stops.length} '
                            '${stops.length == 1 ? 'stop' : 'stops'}',
                            style: TextStyle(
                              color: color,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          Icon(
                            _showStops ? Icons.expand_less : Icons.expand_more,
                            size: 20,
                            color: color,
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (_showStops)
                    for (final stop in stops)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                stop.name,
                                style: const TextStyle(fontSize: 13),
                              ),
                            ),
                            Text(
                              '~${formatTrainTime(stop.arrival)}',
                              style: const TextStyle(
                                fontSize: 12,
                                color: AppColors.muted,
                              ),
                            ),
                          ],
                        ),
                      ),
                ],
              ),
            ),
          ),
        row(
          marker: dot(),
          showLine: false,
          child: stopLine(
            'Get off at ${leg.toStation}',
            '~${formatTrainTime(leg.arrival)}',
          ),
        ),
      ],
    );
  }
}
