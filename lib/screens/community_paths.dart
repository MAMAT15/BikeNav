import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';

import '../api_client.dart';
import '../services/path_service.dart';
import '../theme/app_theme.dart';

// Lists the rider's own submissions and pending paths they can confirm.
class CommunityPathsScreen extends StatefulWidget {
  final String userEmail;
  final LatLng? near;

  const CommunityPathsScreen({super.key, required this.userEmail, this.near});

  @override
  State<CommunityPathsScreen> createState() => _CommunityPathsScreenState();
}

class _CommunityPathsScreenState extends State<CommunityPathsScreen> {
  // Pending paths further away than this are not offered for review.
  static const double nearbyMeters = 25000;

  List<CommunityPath> paths = [];

  bool isLoading = true;
  String? loadError;
  String? confirmingId;

  @override
  void initState() {
    super.initState();
    loadPaths();
  }

  // Loads the community paths shown on this screen from the backend.
  Future<void> loadPaths() async {
    try {
      final loaded = await PathService.loadPaths(near: widget.near);

      if (!mounted) return;

      setState(() {
        paths = loaded;
        isLoading = false;
        loadError = null;
      });
    } catch (error) {
      if (!mounted) return;

      setState(() {
        isLoading = false;
        loadError = error is ApiException
            ? error.message
            : 'Could not load community paths.';
      });
    }
  }

  // Distance from the rider to the closer end of a path
  double? distanceTo(CommunityPath path) {
    final near = widget.near;

    if (near == null || path.points.isEmpty) return null;

    final toStart = PathService.metersBetween(near, path.points.first.point);
    final toEnd = PathService.metersBetween(near, path.points.last.point);

    return toStart < toEnd ? toStart : toEnd;
  }

  // Confirm that the rider rode this path
  // Sends this rider's confirmation, then reloads the path list.
  Future<void> confirmPath(CommunityPath path) async {
    setState(() => confirmingId = path.id);

    CommunityPath? updated;
    String problem = 'Could not confirm this path.';

    try {
      updated = await PathService.confirmPath(path);
    } on ApiException catch (error) {
      // For example a second vote, or a path that is no longer pending.
      problem = error.message;
    } catch (_) {
      // Keep the general message.
    }

    if (!mounted) return;

    setState(() => confirmingId = null);

    if (updated == null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(problem)));
      return;
    }

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          updated.isVerified
              ? 'Path verified! It can now be used in routes.'
              : 'Thanks! Confirmation saved.',
        ),
      ),
    );

    await loadPaths();
  }

  // Section title
  Widget sectionTitle(String title) {
    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 8),
      child: Text(
        title,
        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
      ),
    );
  }

  Widget emptyText(String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Text(text, style: const TextStyle(color: AppColors.muted)),
    );
  }

  // One path with its status and, if allowed, a confirm button
  Widget pathCard(CommunityPath path, {required bool canConfirm}) {
    final details = [
      PathService.formatLength(path.lengthMeters),
      if (path.durationSeconds > 0)
        '${(path.durationSeconds / 60).round()} min',
      if (path.bikeType.isNotEmpty) path.bikeType,
    ].join(' · ');

    final distance = distanceTo(path);
    final alreadyConfirmed = path.myVerdict != null;

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        border: Border.all(color: AppColors.outline),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  path.label,
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: (path.isVerified ? AppColors.green : AppColors.amber)
                      .withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  path.status,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: path.isVerified ? AppColors.green : AppColors.amber,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(details, style: const TextStyle(fontSize: 13)),
          if (path.description.trim().isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              path.description.trim(),
              style: const TextStyle(fontSize: 13, color: AppColors.muted),
            ),
          ],
          const SizedBox(height: 4),
          Text(
            [
              'Confirmations: ${path.confirmations}/${PathService.confirmationsToVerify}',
              if (distance != null)
                '${PathService.formatLength(distance)} away',
            ].join(' · '),
            style: const TextStyle(fontSize: 12, color: AppColors.muted),
          ),
          if (canConfirm) ...[
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: alreadyConfirmed || confirmingId != null
                    ? null
                    : () => confirmPath(path),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.greenTint,
                  foregroundColor: AppColors.green,
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(24),
                  ),
                ),
                icon: Icon(
                  alreadyConfirmed ? Icons.check : Icons.directions_bike,
                ),
                label: Text(alreadyConfirmed ? 'Confirmed' : 'I rode this'),
              ),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final mine = paths.where((path) => path.submittedByMe).toList();

    final toReview = paths.where((path) {
      if (!path.isPending || path.submittedByMe) return false;
      final distance = distanceTo(path);
      return distance == null || distance <= nearbyMeters;
    }).toList();

    if (widget.near != null) {
      toReview.sort(
        (a, b) => (distanceTo(a) ?? 0).compareTo(distanceTo(b) ?? 0),
      );
    }

    final verified = paths
        .where((path) => path.isVerified && !path.submittedByMe)
        .toList();

    return Scaffold(
      appBar: AppBar(title: const Text('Community paths')),
      body: SafeArea(
        child: isLoading
            ? const Center(child: CircularProgressIndicator())
            : loadError != null
            ? Center(child: Text(loadError!))
            : ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  sectionTitle('Paths to review'),
                  if (toReview.isEmpty)
                    emptyText(
                      widget.near == null
                          ? 'No pending paths from other riders.'
                          : 'No pending paths from other riders nearby.',
                    ),
                  for (final path in toReview) pathCard(path, canConfirm: true),

                  sectionTitle('Your submissions'),
                  if (mine.isEmpty)
                    emptyText('You have not submitted a path yet.'),
                  for (final path in mine) pathCard(path, canConfirm: false),

                  if (verified.isNotEmpty) ...[
                    sectionTitle('Verified paths'),
                    for (final path in verified)
                      pathCard(path, canConfirm: false),
                  ],
                ],
              ),
      ),
    );
  }
}
