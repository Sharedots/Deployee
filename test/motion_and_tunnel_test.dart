import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:deployee/src/ui/theme.dart';
import 'package:deployee/src/ui/widgets/motion.dart';

void main() {
  testWidgets(
    'ConsolePageRoute animates paired parallax push and pop cleanly',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ConsoleTokens.buildTheme(),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () {
                    Navigator.of(context).push(
                      ConsolePageRoute<void>(
                        builder: (_) => const Scaffold(
                          body: Center(child: Text('Second screen')),
                        ),
                      ),
                    );
                  },
                  child: const Text('Push'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Push'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 170));
      expect(find.text('Second screen'), findsOneWidget);
      await tester.pumpAndSettle();

      Navigator.of(tester.element(find.text('Second screen'))).pop();
      await tester.pumpAndSettle();
      expect(find.text('Second screen'), findsNothing);
      expect(find.text('Push'), findsOneWidget);
    },
  );

  testWidgets(
    'TabMotionWrapper and ConsoleSwitcher complete transitions without ticker leaks',
    (tester) async {
      var activeTab = 0;
      var mode = 'repo';

      await tester.pumpWidget(
        MaterialApp(
          theme: ConsoleTokens.buildTheme(),
          home: StatefulBuilder(
            builder: (context, setState) => Scaffold(
              body: Column(
                children: [
                  ElevatedButton(
                    onPressed: () => setState(() {
                      activeTab = activeTab == 0 ? 1 : 0;
                      mode = mode == 'repo' ? 'image' : 'repo';
                    }),
                    child: const Text('Switch'),
                  ),
                  TabMotionWrapper(
                    active: activeTab == 0,
                    child: const Text('Tab Zero'),
                  ),
                  ConsoleSwitcher(
                    child: Text(
                      mode == 'repo' ? 'Repo View' : 'Image View',
                      key: ValueKey(mode),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      expect(find.text('Repo View'), findsOneWidget);
      await tester.tap(find.text('Switch'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pumpAndSettle();
      expect(find.text('Image View'), findsOneWidget);
    },
  );

  testWidgets('ConsoleTokens.motion respects disableAnimations', (tester) async {
    late Duration disabled;
    late Duration enabled;

    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: Builder(
          builder: (context) {
            disabled = ConsoleTokens.motion(context, 340);
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(disableAnimations: false),
        child: Builder(
          builder: (context) {
            enabled = ConsoleTokens.motion(context, 340);
            return const SizedBox.shrink();
          },
        ),
      ),
    );

    expect(disabled, Duration.zero);
    expect(enabled, const Duration(milliseconds: 340));
  });
}
