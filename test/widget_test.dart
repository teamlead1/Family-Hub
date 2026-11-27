import 'package:flutter_test/flutter_test.dart';

import 'package:family_hub/app.dart';

void main() {
  testWidgets('FamilyHubApp renders bootstrap placeholder', (tester) async {
    await tester.pumpWidget(const FamilyHubApp());
    expect(find.text('Family Hub'), findsOneWidget);
  });
}
