import 'package:flutter/material.dart';

import '../app_colors.dart';
import '../services/appearance_controller.dart';

/// Light/Dark selector shown inside the Shop Owner's Account & Settings.
/// Renders nothing unless a Shop Owner session is active, so it can never be
/// reached by a Teller even if mistakenly placed on another screen.
class AppearanceSelector extends StatelessWidget {
  final AppearanceController? controller;

  const AppearanceSelector({super.key, this.controller});

  @override
  Widget build(BuildContext context) {
    final appearance = controller ?? AppearanceController.instance;
    return ListenableBuilder(
      listenable: appearance,
      builder: (context, _) {
        if (!appearance.canChange) return const SizedBox.shrink();
        final colors = context.appColors;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Appearance',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: colors.ink,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Applies to your Shop Owner account on this device.',
              style: TextStyle(color: colors.muted, fontSize: 12),
            ),
            const SizedBox(height: 10),
            SegmentedButton<ThemeMode>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(
                  value: ThemeMode.light,
                  icon: Icon(Icons.light_mode_outlined),
                  label: Text('Light'),
                ),
                ButtonSegment(
                  value: ThemeMode.dark,
                  icon: Icon(Icons.dark_mode_outlined),
                  label: Text('Dark'),
                ),
              ],
              selected: {appearance.mode},
              onSelectionChanged: (selection) =>
                  appearance.setOwnerMode(selection.first),
            ),
          ],
        );
      },
    );
  }
}
