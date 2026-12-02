import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:milemaid/core/constants/app_colors.dart';
import 'package:milemaid/core/services/workday_session_service.dart';

/// Shown after a Home→Home loop closes. It opens the day's review and does
/// not confirm drives on its own — the end-of-day summary is that ask.
class WorkdayPromptBanner extends StatefulWidget {
  const WorkdayPromptBanner({super.key});

  @override
  State<WorkdayPromptBanner> createState() => _WorkdayPromptBannerState();
}

class _WorkdayPromptBannerState extends State<WorkdayPromptBanner> {
  final _service = WorkdaySessionService.instance;

  @override
  void initState() {
    super.initState();
    _service.pending.addListener(_onPending);
    _service.loadPending();
  }

  @override
  void dispose() {
    _service.pending.removeListener(_onPending);
    super.dispose();
  }

  void _onPending() {
    if (mounted) setState(() {});
  }

  Future<void> _openDayReview() async {
    await _service.clearPending();
    if (!mounted) return;
    context.push('/day-review');
  }

  Future<void> _reviewOneByOne(PendingWorkdayPrompt prompt) async {
    await _service.openFocusedReview(prompt.tripIds);
    if (!mounted) return;
    context.push('/review');
  }

  Future<void> _dismiss() async {
    await _service.clearPending();
  }

  @override
  Widget build(BuildContext context) {
    final prompt = _service.pending.value;
    if (prompt == null || prompt.tripIds.isEmpty) {
      return const SizedBox.shrink();
    }

    final scheme = Theme.of(context).colorScheme;
    final miles = prompt.totalMiles.toStringAsFixed(1);
    final label = prompt.driveCount == 1
        ? '1 drive ($miles mi) since you left home'
        : '${prompt.driveCount} drives ($miles mi) since you left home';

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Material(
        color: AppColors.primary.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Back home',
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurface,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                label,
                style: TextStyle(
                  fontSize: 13,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: _openDayReview,
                child: const Text('Review drives'),
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  Expanded(
                    child: TextButton(
                      onPressed: () => _reviewOneByOne(prompt),
                      child: const Text('Swipe through them'),
                    ),
                  ),
                  TextButton(
                    onPressed: _dismiss,
                    child: const Text('Not now'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
