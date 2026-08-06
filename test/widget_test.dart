import 'package:flutter_test/flutter_test.dart';
import 'package:get_storage/get_storage.dart';

import 'package:off_grid_mesh/main.dart';

void main() {
  testWidgets('renders the off-grid mesh app', (tester) async {
    await GetStorage.init();
    await tester.pumpWidget(const OffGridMeshApp());
    expect(find.text('Off-Grid Mesh'), findsOneWidget);
  });
}
