import 'package:defensys/theme/app_theme.dart';
import 'package:defensys/widgets/repository/title_review_card.dart';
import 'package:defensys/widgets/shadcn/defensys_shadcn_scope.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/capture_preview.dart';
import '../helpers/pump_app.dart';

void main() {
  setUpAll(() => loadPreviewFonts(force: true));
  for (final dark in [false, true]) {
    for (final width in [390.0, 900.0]) {
      testWidgets('title states fit at $width, dark=$dark', (tester) async {
        await tester.binding.setSurfaceSize(Size(width, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await pumpDefensysWidget(
          tester,
          DefensysShadcnScope(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  for (final entry in {
                    'submitted': 'Awaiting title review',
                    'changes_requested': 'Title revision requested',
                    'accepted': 'Title accepted',
                    'draft': 'Awaiting student submission',
                  }.entries)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 24),
                      child: TitleReviewCard(
                        concept: {
                          'title':
                              'AI-Powered Waste Sorting & Recyclable Material Identification System',
                          'title_review': {
                            'state': entry.key,
                            'status_label': entry.value,
                            'can_accept': entry.key == 'submitted',
                            'can_request_revision':
                                entry.key == 'submitted' ||
                                entry.key == 'accepted',
                          },
                        },
                        onAction: (_, _, _) async => true,
                      ),
                    ),
                ],
              ),
            ),
          ),
          theme: dark ? AppTheme.mistDarkTheme : AppTheme.theme,
        );
        expect(find.text('Awaiting title review'), findsOneWidget);
        expect(find.text('Title revision requested'), findsOneWidget);
        expect(find.text('Title accepted'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await capturePreview(
          tester,
          find.byType(SingleChildScrollView),
          'title-states-${width.toInt()}-${dark ? 'dark' : 'light'}',
          viewport: true,
        );
      });
    }
  }
}
