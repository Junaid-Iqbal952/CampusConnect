// Tests for SCRUM-40: live countdown for the lender and the borrower.
// Uses fake APIs, so the backend does NOT need to be running.
// Run with:  flutter test test/rental_countdown_test.dart
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/my_requests_section.dart';
import 'package:frontend/pending_requests_section.dart';
import 'package:frontend/rental_countdown.dart';
import 'package:frontend/rental_request_api.dart';
import 'package:shared_preferences/shared_preferences.dart';

class FakeApi extends RentalRequestApi {
  final List<IncomingRequest> incoming;
  final List<OutgoingRequest> outgoing;
  FakeApi({this.incoming = const [], this.outgoing = const []});

  @override
  Future<List<IncomingRequest>> getIncoming({required String token}) async => incoming;

  @override
  Future<List<OutgoingRequest>> getOutgoing({required String token}) async => outgoing;
}

IncomingRequest approvedForOwner(DateTime endTime) => IncomingRequest(
      requestId: 12,
      listingId: 5,
      listingName: 'Lab Coat',
      listingPhoto: '',
      maxDurationDays: 3,
      borrowerName: 'Bilal Raza',
      borrowerErp: '34567',
      requestedAt: DateTime(2026, 12, 5, 14, 30),
      status: 'approved',
      endTime: endTime,
      threadId: 42,
    );

OutgoingRequest approvedForBorrower(DateTime endTime) => OutgoingRequest(
      requestId: 2,
      listingId: 20,
      listingName: 'Arduino kit',
      listingPhoto: '',
      ownerName: 'Ali Khan',
      status: 'approved',
      requestedAt: DateTime(2026, 12, 8, 10, 0),
      endTime: endTime,
      threadId: 7,
    );

Future<void> pumpPage(WidgetTester tester, Widget section) async {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(body: SingleChildScrollView(child: section)),
  ));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({'auth_token': 'tok'}));

  group('formatTimeLeft', () {
    test('more than a day shows days and hours', () {
      expect(formatTimeLeft(const Duration(days: 2, hours: 4, minutes: 30)), '2d 4h left');
    });
    test('more than an hour shows hours and minutes', () {
      expect(formatTimeLeft(const Duration(hours: 3, minutes: 12, seconds: 50)), '3h 12m left');
    });
    test('under an hour shows minutes and seconds', () {
      expect(formatTimeLeft(const Duration(minutes: 12, seconds: 5)), '12m 05s left');
      expect(formatTimeLeft(const Duration(seconds: 9)), '0m 09s left');
    });
    test('zero or past shows 0s left', () {
      expect(formatTimeLeft(Duration.zero), '0s left');
      expect(formatTimeLeft(const Duration(minutes: -5)), '0s left');
    });
  });

  testWidgets('lender sees a countdown on an approved rental', (tester) async {
    final end = DateTime.now().add(const Duration(days: 2, hours: 5));
    await pumpPage(tester, PendingRequestsSection(api: FakeApi(incoming: [approvedForOwner(end)])));

    expect(find.byKey(const Key('countdown_12')), findsOneWidget);
    expect(find.textContaining('2d '), findsOneWidget);
    expect(find.textContaining('Until '), findsOneWidget);
    await tester.pumpWidget(const SizedBox()); // stops the countdown timer
  });

  testWidgets('borrower sees a countdown on an accepted request', (tester) async {
    final end = DateTime.now().add(const Duration(hours: 3, minutes: 30));
    await pumpPage(tester, MyRequestsSection(api: FakeApi(outgoing: [approvedForBorrower(end)])));

    expect(find.byKey(const Key('my_countdown_2')), findsOneWidget);
    expect(find.textContaining('3h '), findsOneWidget);
    expect(find.byKey(const Key('my_end_2')), findsOneWidget); // "Rental ends ..." still there
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('no countdown once the rental has ended', (tester) async {
    final ended = DateTime.now().subtract(const Duration(hours: 1));
    await pumpPage(tester, PendingRequestsSection(api: FakeApi(incoming: [approvedForOwner(ended)])));

    expect(find.byKey(const Key('countdown_12')), findsNothing);
    expect(find.byKey(const Key('collect_12')), findsOneWidget); // "Collect your item!"
  });

  testWidgets('when the countdown reaches zero the borrower card switches to "Ended"',
      (tester) async {
    final end = DateTime.now().add(const Duration(milliseconds: 1500));
    await pumpPage(tester, MyRequestsSection(api: FakeApi(outgoing: [approvedForBorrower(end)])));
    expect(find.byKey(const Key('my_countdown_2')), findsOneWidget);

    // Let real time pass the end, then let the countdown's timer tick.
    await tester.runAsync(() => Future.delayed(const Duration(seconds: 2)));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();

    expect(find.byKey(const Key('my_countdown_2')), findsNothing);
    expect(find.byKey(const Key('my_ended_2')), findsOneWidget); // "Please return the item"
  });
}
