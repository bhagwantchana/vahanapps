import 'package:fleet_monitor/cubits/auth_cubit/auth_cubit.dart';
import 'package:fleet_monitor/cubits/auth_cubit/auth_state.dart';
import 'package:fleet_monitor/cubits/home_cubit/home_cubit.dart';
import 'package:fleet_monitor/cubits/home_cubit/home_state.dart';
import 'package:fleet_monitor/cubits/profile_cubit/profile_cubit.dart';
import 'package:fleet_monitor/cubits/profile_cubit/profile_state.dart';
import 'package:fleet_monitor/cubits/vehicles_cubit/vehicle_cubit.dart';
import 'package:fleet_monitor/cubits/vehicles_cubit/vehicle_state.dart';
import 'package:fleet_monitor/l10n/app_strings.dart';
import 'package:fleet_monitor/models/dashboard_model.dart';
import 'package:fleet_monitor/models/vechile_list_model.dart';
import 'package:fleet_monitor/networks/network_api.dart';
import 'package:fleet_monitor/providers/login_provider.dart';
import 'package:fleet_monitor/screens/login_screen.dart';
import 'package:fleet_monitor/screens/student_map_screen.dart';
import 'package:fleet_monitor/screens/vehicle_list.dart';
import 'package:fleet_monitor/services/offline_cache.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeAuthCubit extends AuthCubit {
  @override
  Future<void> initialize() async {
    emit(AuthLoggedOutState());
  }
}

class _FakeHomeCubit extends HomeCubit {
  _FakeHomeCubit() {
    emit(HomeLoggedInState(
      dashboardModel: const DashboardModel(
        flag: 1,
        data: DashboardData(unreadAlertCount: 2),
      ),
    ));
  }

  @override
  Future<void> fetchHomeData({DateTime? date}) async {}
}

class _FakeVehicleCubit extends VehicleCubit {
  _FakeVehicleCubit() {
    emit(VehicleLoggedInState(
      vechileListModel: const VehicleListModel(flag: 1, count: 0),
    ));
  }

  @override
  Future<void> fetchVehicles() async {}
}

class _FakeProfileCubit extends ProfileCubit {
  _FakeProfileCubit() {
    emit(ProfileInitialState());
  }

  @override
  Future<void> fetchProfile() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(const <String, Object>{});
  });

  test('NetworkApi.buildOptions leaves Content-Type unset for FormData', () {
    final opts = NetworkApi.buildOptions(authToken: 'abc');
    expect(opts.headers?['X-Auth-Token'], 'abc');
    expect(opts.headers?.containsKey('Content-Type'), isFalse);
  });

  testWidgets('LoginScreen toggles password visibility and fits at 360x640', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final authCubit = _FakeAuthCubit();
    final homeCubit = _FakeHomeCubit();
    addTearDown(authCubit.close);
    addTearDown(homeCubit.close);

    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider<AuthCubit>.value(value: authCubit),
          BlocProvider<HomeCubit>.value(value: homeCubit),
        ],
        child: MaterialApp(
          localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
            AppStrings.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: AppStrings.supportedLocales,
          home: ChangeNotifierProvider<LoginProvider>(
            create: (ctx) => LoginProvider(ctx),
            child: const LoginScreen(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final passwordField = tester.widgetList<EditableText>(find.byType(EditableText)).last;
    expect(passwordField.obscureText, isTrue);

    await tester.tap(find.byIcon(LucideIcons.eyeOff));
    await tester.pumpAndSettle();

    final unmaskedField = tester.widgetList<EditableText>(find.byType(EditableText)).last;
    expect(unmaskedField.obscureText, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('VehicleListWidget bell icon follows dark theme onSurface contrast', (tester) async {
    final homeCubit = _FakeHomeCubit();
    final vehicleCubit = _FakeVehicleCubit();
    final profileCubit = _FakeProfileCubit();
    addTearDown(homeCubit.close);
    addTearDown(vehicleCubit.close);
    addTearDown(profileCubit.close);

    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider<HomeCubit>.value(value: homeCubit),
          BlocProvider<VehicleCubit>.value(value: vehicleCubit),
          BlocProvider<ProfileCubit>.value(value: profileCubit),
        ],
        child: MaterialApp(
          theme: ThemeData.dark(),
          localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
            AppStrings.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: AppStrings.supportedLocales,
          home: const VehicleListWidget(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final bell = tester.widget<Icon>(find.byIcon(LucideIcons.bell));
    expect(bell.color, isNot(const Color(0xFF1A1A1A)));
    expect(tester.takeException(), isNull);
  });

  testWidgets('StudentMapScreen renders cleanly on compact 320x568 phones', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 568));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final authCubit = _FakeAuthCubit();
    final homeCubit = _FakeHomeCubit();
    final vehicleCubit = _FakeVehicleCubit();
    final profileCubit = _FakeProfileCubit();
    addTearDown(authCubit.close);
    addTearDown(homeCubit.close);
    addTearDown(vehicleCubit.close);
    addTearDown(profileCubit.close);

    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider<AuthCubit>.value(value: authCubit),
          BlocProvider<HomeCubit>.value(value: homeCubit),
          BlocProvider<VehicleCubit>.value(value: vehicleCubit),
          BlocProvider<ProfileCubit>.value(value: profileCubit),
        ],
        child: const MaterialApp(
          localizationsDelegates: <LocalizationsDelegate<dynamic>>[
            AppStrings.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: AppStrings.supportedLocales,
          home: StudentMapScreen(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.byType(StudentMapScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('StudentMapScreen shows telemetry pill, recenter & traffic buttons cleanly', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    await OfflineCache.saveVehicleList(<String, dynamic>{
      'flag': 1,
      'message': 'OK',
      'data': <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 32,
          'v_name': 'BUS',
          'v_registration_no': 'PB08FQ1048-B3',
          'imei': '868720065148128',
          'latitude': '31.326',
          'longitude': '75.576',
          'speed': '34',
          'acc': '1',
          'ts': nowMs,
          'mobile_map_mode': 'native',
          'mobile_map_provider': 'google',
        },
      ],
    });

    final authCubit = _FakeAuthCubit();
    final homeCubit = _FakeHomeCubit();
    final vehicleCubit = _FakeVehicleCubit();
    final profileCubit = _FakeProfileCubit();
    addTearDown(authCubit.close);
    addTearDown(homeCubit.close);
    addTearDown(vehicleCubit.close);
    addTearDown(profileCubit.close);

    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider<AuthCubit>.value(value: authCubit),
          BlocProvider<HomeCubit>.value(value: homeCubit),
          BlocProvider<VehicleCubit>.value(value: vehicleCubit),
          BlocProvider<ProfileCubit>.value(value: profileCubit),
        ],
        child: const MaterialApp(
          localizationsDelegates: <LocalizationsDelegate<dynamic>>[
            AppStrings.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: AppStrings.supportedLocales,
          home: StudentMapScreen(),
        ),
      ),
    );

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.text('34 km/h'), findsOneWidget);
    expect(find.text('Just now'), findsOneWidget);
    expect(find.byIcon(Icons.my_location_rounded), findsOneWidget);
    expect(find.byIcon(Icons.traffic_rounded), findsOneWidget);

    await tester.tap(find.byIcon(Icons.my_location_rounded));
    await tester.pump();
    await tester.tap(find.byIcon(Icons.traffic_rounded));
    await tester.pump();

    expect(tester.takeException(), isNull);
  });
}
