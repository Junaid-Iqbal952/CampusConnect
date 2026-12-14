// Tests for SCRUM-41 ("Returned early") and SCRUM-43 ("Item collected").
// Uses fake APIs, so the backend does NOT need to be running.
// Run with:  flutter test test/close_rental_test.dart
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api_service.dart';
import 'package:frontend/my_requests_section.dart';
import 'package:frontend/pending_requests_section.dart';
import 'package:frontend/rental_request_api.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Pretends to be the backend: closing the rental removes it from Requests.
class FakeCloseApi extends RentalRequestApi {
  List<IncomingRequest> incoming;
  final List<OutgoingRequest> outgoing;
  final Exception? closeError;
  int? closedRequestId;

  FakeCloseApi({this.incoming = const [], this.outgoing = const [], this.closeError});

  @override
  Future<List<IncomingRequest>> getIncoming({required String token}) async => incoming;

  @override
  Future<List<OutgoingRequest>> getOutgoing({required String token}) async => outgoing;

  @override
  Future<String> completeRental({required String token, required int requestId}) async {
    if (closeError != null) throw closeError!;
    closedRequestId = requestId;
    incoming = []; // the item is available again, so the request card goes away
    return 'Rental closed. Lab Coat is available to rent again';
  }
}

IncomingRequest rentedOut(DateTime endTime) => IncomingRequest(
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

final ended = DateTime.now().subtract(const Duration(hours: 2));
final later = DateTime.now().add(const Duration(days: 1));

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

  testWidgets('SCRUM-43: after the end time the lender can mark the item collected',
      (tester) async {
    final api = FakeCloseApi(incoming: [rentedOut(ended)]);
    var listingsReloaded = 0;
    await pumpPage(
      tester,
      PendingRequestsSection(api: api, onApproved: () => listingsReloaded++),
    );

    expect(find.byKey(const Key('collect_12')), findsOneWidget);
    expect(find.byKey(const Key('returned_early_12')), findsNothing);

    await tester.tap(find.byKey(const Key('collected_12')));
    await tester.pumpAndSettle();
    expect(find.text('Item collected?'), findsOneWidget);

    await tester.tap(find.byKey(const Key('confirm_close_rental')));
    await tester.pumpAndSettle();

    expect(api.closedRequestId, 12);
    expect(find.text('Rental closed. Lab Coat is available to rent again'), findsOneWidget);
    expect(find.byKey(const Key('approved_12')), findsNothing); // card is gone
    expect(listingsReloaded, 1); // My Listings reloads (no longer Active)
  });

  testWidgets('SCRUM-41: before the end time the lender can mark it returned early',
      (tester) async {
    final api = FakeCloseApi(incoming: [rentedOut(later)]);
    await pumpPage(tester, PendingRequestsSection(api: api));

    expect(find.byKey(const Key('countdown_12')), findsOneWidget);
    expect(find.byKey(const Key('collected_12')), findsNothing);

    await tester.tap(find.byKey(const Key('returned_early_12')));
    await tester.pumpAndSettle();
    expect(find.text('Returned early?'), findsOneWidget);

    await tester.tap(find.byKey(const Key('confirm_close_rental')));
    await tester.pumpAndSettle();

    expect(api.closedRequestId, 12);
    expect(find.byKey(const Key('countdown_12')), findsNothing); // countdown stopped
  });

  testWidgets('Cancel in the pop-up changes nothing', (tester) async {
    final api = FakeCloseApi(incoming: [rentedOut(ended)]);
    await pumpPage(tester, PendingRequestsSection(api: api));

    await tester.tap(find.byKey(const Key('collected_12')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(api.closedRequestId, isNull);
    expect(find.byKey(const Key('approved_12')), findsOneWidget);
  });

  testWidgets('a server error shows its message and keeps the card', (tester) async {
    final api = FakeCloseApi(
      incoming: [rentedOut(ended)],
      closeError: AuthException('This rental is already closed'),
    );
    await pumpPage(tester, PendingRequestsSection(api: api));

    await tester.tap(find.byKey(const Key('collected_12')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('confirm_close_rental')));
    await tester.pumpAndSettle();

    expect(find.text('This rental is already closed'), findsOneWidget);
    expect(find.byKey(const Key('approved_12')), findsOneWidget);
  });

  testWidgets('borrower sees "Returned" once the owner closes the rental', (tester) async {
    final api = FakeCloseApi(outgoing: [
      OutgoingRequest(
        requestId: 2,
        listingId: 20,
        listingName: 'Arduino kit',
        listingPhoto: '',
        ownerName: 'Ali Khan',
        status: 'approved',
        requestedAt: DateTime(2026, 12, 8, 10, 0),
        endTime: null, // the backend stops sending it once the rental is complete
        threadId: 7,
        rentalStatus: 'complete',
      ),
    ]);
    await pumpPage(tester, MyRequestsSection(api: api));

    expect(find.text('Returned'), findsOneWidget);
    expect(find.text('Accepted'), findsNothing);
    expect(find.byKey(const Key('my_returned_2')), findsOneWidget);
    expect(find.byKey(const Key('my_countdown_2')), findsNothing);
    expect(find.byKey(const Key('my_ended_2')), findsNothing); // no "Please return the item"
  });
}
