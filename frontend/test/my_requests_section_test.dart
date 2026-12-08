// Widget tests for SCRUM-53: "My Requests" (borrower side) on My Dashboard.
// Uses a fake API, so the backend does NOT need to be running.
// Run with:  flutter test
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api_service.dart';
import 'package:frontend/chat_screen.dart';
import 'package:frontend/dashboard.dart';
import 'package:frontend/listing_api.dart';
import 'package:frontend/listing_model.dart';
import 'package:frontend/my_requests_section.dart';
import 'package:frontend/rental_request_api.dart';
import 'package:shared_preferences/shared_preferences.dart';

OutgoingRequest mine(int id, String item, String status,
        {DateTime? endTime, int? threadId}) =>
    OutgoingRequest(
      requestId: id,
      listingId: id * 10,
      listingName: item,
      listingPhoto: '',
      ownerName: 'Ali Khan',
      status: status,
      requestedAt: DateTime(2026, 12, 8, 10, 0),
      endTime: endTime,
      threadId: threadId,
    );

class FakeMyRequestsApi extends RentalRequestApi {
  final List<OutgoingRequest> items;
  final Exception? error;
  FakeMyRequestsApi(this.items, {this.error});

  @override
  Future<List<OutgoingRequest>> getOutgoing({required String token}) async {
    if (error != null) throw error!;
    return items;
  }

  @override
  Future<List<IncomingRequest>> getIncoming({required String token}) async => [];
}

class FakeListingApi extends ListingApi {
  @override
  Future<List<Listing>> getMyListings(String token) async => [];
}

final _pushed = _PushObserver();

Future<void> pumpSection(WidgetTester tester, FakeMyRequestsApi api) async {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    navigatorObservers: [_pushed],
    home: Scaffold(body: SingleChildScrollView(child: MyRequestsSection(api: api))),
  ));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({'auth_token': 'tok'}));

  testWidgets('shows each request with Pending / Accepted / Rejected', (tester) async {
    await pumpSection(
      tester,
      FakeMyRequestsApi([
        mine(1, 'Lab Coat', 'pending'),
        mine(2, 'Arduino kit', 'approved',
            endTime: DateTime.now().add(const Duration(days: 1)), threadId: 7),
        mine(3, 'Calculator', 'declined'),
      ]),
    );

    expect(find.text('Lab Coat'), findsOneWidget);
    expect(find.text('Owner: Ali Khan'), findsNWidgets(3));
    expect(find.text('Pending'), findsOneWidget);
    expect(find.text('Accepted'), findsOneWidget);
    expect(find.text('Rejected'), findsOneWidget);
    expect(find.byKey(const Key('my_end_2')), findsOneWidget); // "Rental ends ..."
    // Only the accepted one can chat.
    expect(find.byKey(const Key('my_chat_2')), findsOneWidget);
    expect(find.byKey(const Key('my_chat_1')), findsNothing);
    expect(find.byKey(const Key('my_chat_3')), findsNothing);
  });

  testWidgets('after the end time an accepted rental asks to return the item',
      (tester) async {
    await pumpSection(
      tester,
      FakeMyRequestsApi([
        mine(2, 'Arduino kit', 'approved',
            endTime: DateTime.now().subtract(const Duration(hours: 3)), threadId: 7),
      ]),
    );
    expect(find.byKey(const Key('my_ended_2')), findsOneWidget);
    expect(find.textContaining('Please return the item'), findsOneWidget);
    expect(find.byKey(const Key('my_end_2')), findsNothing);
  });

  testWidgets('Chat opens the chat with the owner', (tester) async {
    await pumpSection(
      tester,
      FakeMyRequestsApi([
        mine(2, 'Arduino kit', 'approved',
            endTime: DateTime.now().add(const Duration(days: 1)), threadId: 7),
      ]),
    );
    await tester.tap(find.byKey(const Key('my_chat_2')));
    await tester.pump();

    final route = _pushed.last as MaterialPageRoute;
    final page = route.builder(tester.element(find.byType(Scaffold).first));
    expect(page, isA<ChatScreen>());
    expect((page as ChatScreen).threadId, 7);
    await tester.pumpWidget(const SizedBox()); // close it (stops the chat's timer)
  });

  testWidgets('nothing requested shows a friendly message', (tester) async {
    await pumpSection(tester, FakeMyRequestsApi([]));
    expect(find.text("You haven't requested anything yet"), findsOneWidget);
  });

  testWidgets('load error shows a message, not a crash', (tester) async {
    await pumpSection(tester, FakeMyRequestsApi([], error: AuthException('boom')));
    expect(find.byKey(const Key('my_requests_error')), findsOneWidget);
  });

  testWidgets('dashboard shows My Requests under Requests', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: MyDashboardScreen(
        api: FakeListingApi(),
        requestsApi: FakeMyRequestsApi([mine(1, 'Lab Coat', 'pending')]),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Requests'), findsOneWidget);
    expect(find.text('My Requests'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('My Requests')).dy,
      greaterThan(tester.getTopLeft(find.text('Requests')).dy),
    );
    expect(find.text('Pending'), findsOneWidget);
  });
}

/// Remembers the last page pushed, so a test can check where a button goes.
class _PushObserver extends NavigatorObserver {
  Route<dynamic>? last;
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => last = route;
}
