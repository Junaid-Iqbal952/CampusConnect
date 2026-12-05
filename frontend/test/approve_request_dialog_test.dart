// Widget tests for SCRUM-39 + SCRUM-49: approve dialog with "Rental ends".
// Uses a fake API, so the backend does NOT need to be running.
// Run with:  flutter test
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api_service.dart';
import 'package:frontend/approve_request_dialog.dart';
import 'package:frontend/rental_request_api.dart';
import 'package:frontend/welcome_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

class FakeApproveApi extends RentalRequestApi {
  int calls = 0;
  int? lastRequestId;
  DateTime? lastEndTime;
  Exception? error;
  FakeApproveApi({this.error});

  @override
  Future<String> approveRequest({
    required String token,
    required int requestId,
    required DateTime endTime,
  }) async {
    calls++;
    lastRequestId = requestId;
    lastEndTime = endTime;
    if (error != null) throw error!;
    return 'Request approved. 2 other requests declined.';
  }
}

/// A page with one "Approve" button that opens the dialog; records the result.
Future<void> pumpPage(
  WidgetTester tester,
  FakeApproveApi api,
  List<bool> results, {
  int? maxDays,
}) async {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: Builder(
        builder: (context) => ElevatedButton(
          onPressed: () async {
            results.add(await confirmAndApproveRequest(
              context,
              requestId: 7,
              borrowerName: 'Sara Ahmed',
              listingName: 'Lab coat',
              maxDurationDays: maxDays,
              api: api,
            ));
          },
          child: const Text('Approve'),
        ),
      ),
    ),
  ));
  await tester.tap(find.text('Approve'));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({'auth_token': 'tok'}));

  testWidgets('shows who, what, a default end time and what will happen', (tester) async {
    await pumpPage(tester, FakeApproveApi(), []);
    expect(find.text('Approve request?'), findsOneWidget);
    expect(find.text('Rent "Lab coat" to Sara Ahmed?'), findsOneWidget);
    expect(find.text('Rental ends'), findsOneWidget);
    expect(find.byKey(const Key('approve_end_text')), findsOneWidget);
    expect(find.textContaining('declined automatically'), findsOneWidget);
    expect(find.byKey(const Key('approve_problem')), findsNothing);
  });

  testWidgets('Cancel does not call the backend', (tester) async {
    final api = FakeApproveApi();
    final results = <bool>[];
    await pumpPage(tester, api, results);

    await tester.tap(find.byKey(const Key('approve_cancel')));
    await tester.pumpAndSettle();

    expect(api.calls, 0);
    expect(results, [false]);
  });

  testWidgets('APPROVE sends the request id and an end time about a day ahead',
      (tester) async {
    final api = FakeApproveApi();
    final results = <bool>[];
    await pumpPage(tester, api, results);

    await tester.tap(find.byKey(const Key('approve_confirm')));
    await tester.pumpAndSettle();

    expect(api.calls, 1);
    expect(api.lastRequestId, 7);
    final hoursAhead = api.lastEndTime!.difference(DateTime.now()).inMinutes / 60;
    expect(hoursAhead, greaterThan(22));
    expect(hoursAhead, lessThanOrEqualTo(24));
    expect(results, [true]);
    expect(find.text('Request approved. 2 other requests declined.'), findsOneWidget);
  });

  testWidgets('default end time never exceeds a 1-day maximum', (tester) async {
    final api = FakeApproveApi();
    await pumpPage(tester, api, [], maxDays: 1);

    await tester.tap(find.byKey(const Key('approve_confirm')));
    await tester.pumpAndSettle();

    expect(api.lastEndTime!.isAfter(DateTime.now().add(const Duration(days: 1))), isFalse);
  });

  testWidgets('backend error is shown and returns false', (tester) async {
    final api = FakeApproveApi(error: AuthException('This request is no longer pending'));
    final results = <bool>[];
    await pumpPage(tester, api, results);

    await tester.tap(find.byKey(const Key('approve_confirm')));
    await tester.pumpAndSettle();

    expect(results, [false]);
    expect(find.text('This request is no longer pending'), findsOneWidget);
  });

  testWidgets('expired login goes back to Welcome', (tester) async {
    final api = FakeApproveApi(error: SessionExpiredException('Session expired. Please log in again'));
    await pumpPage(tester, api, []);

    await tester.tap(find.byKey(const Key('approve_confirm')));
    await tester.pumpAndSettle();

    expect(find.byType(WelcomeScreen), findsOneWidget);
  });

  test('formatEndTime is readable', () {
    expect(formatEndTime(DateTime(2026, 12, 2, 17, 5)), 'Wed 2 Dec 2026, 5:05 PM');
    expect(formatEndTime(DateTime(2026, 12, 3, 0, 0)), 'Thu 3 Dec 2026, 12:00 AM');
  });
}
