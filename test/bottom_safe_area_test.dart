import 'package:fleet_monitor/cubits/vehicles_cubit/vehicle_cubit.dart';
import 'package:fleet_monitor/screens/geofence_screen.dart';
import 'package:fleet_monitor/screens/position_certificate_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(const <String, Object>{});
  });

  Widget wrapWithAndroidNavBar(Widget child) {
    return MediaQuery(
      data: const MediaQueryData(
        size: Size(360, 640),
        padding: EdgeInsets.only(top: 24, bottom: 48),
        viewPadding: EdgeInsets.only(top: 24, bottom: 48),
      ),
      child: MaterialApp(home: child),
    );
  }

  testWidgets('Geofence editor bottom buttons stay above 48dp Android nav bar on 360x640', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final cubit = VehicleCubit();
    addTearDown(cubit.close);

    await tester.pumpWidget(
      BlocProvider<VehicleCubit>.value(
        value: cubit,
        child: wrapWithAndroidNavBar(const GeofenceScreen()),
      ),
    );
    await tester.pumpAndSettle();

    // Open the add-geofence modal bottom sheet.
    await tester.tap(find.byType(FloatingActionButton));
    await tester.pumpAndSettle();

    final saveBtn = find.widgetWithText(ElevatedButton, 'Save');
    expect(saveBtn, findsOneWidget);
    final rect = tester.getRect(saveBtn);
    expect(rect.bottom, lessThanOrEqualTo(640.0 - 48.0),
        reason: 'Save button must sit above the 48dp system bottom bar');
    expect(tester.takeException(), isNull);
  });

  testWidgets('PositionCertificateScreen keeps bottom SafeArea inset clear on 360x640', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      wrapWithAndroidNavBar(
        const PositionCertificateScreen(
          vehicleId: 1,
          vehicleLabel: 'PB-10HV-7118',
        ),
      ),
    );
    await tester.pumpAndSettle();

    final safe = tester.widget<SafeArea>(find.byType(SafeArea).first);
    expect(safe.bottom, isTrue);
    expect(safe.top, isFalse);
    expect(tester.takeException(), isNull);
  });
}
