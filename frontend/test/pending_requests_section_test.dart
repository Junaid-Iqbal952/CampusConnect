// Widget tests for SCRUM-38: "Pending requests" on My Dashboard.
// Uses fake APIs, so the backend does NOT need to be running.
// Run with:  flutter test
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api_service.dart';
import 'package:frontend/chat_screen.dart';
import 'package:frontend/dashboard.dart';
import 'package:frontend/listing_api.dart';
import 'package:frontend/listing_model.dart';
import 'package:frontend/pending_requests_section.dart';
import 'package:frontend/rental_request_api.dart';
import 'package:shared_preferences/shared_preferences.dart';

IncomingRequest req(int id, int listingId, String item, String borrower, String erp,
        {String status = 'pending', DateTime? endTime, int? threadId}) =>
    IncomingRequest(
      requestId: id,
      listingId: listingId,
      listingName: item,
      listingPhoto: '',
      maxDurationDays: 3,
      borrowerName: borrower,
      borrowerErp: erp,
      requestedAt: DateTime(2026, 12, 5, 14, 30),
      status: status,
      endTime: endTime,
      threadId: threadId,
    );

/// Pretends to be the backend: approving one request declines the others for
/// that item (they disappear) and the approved one stays, with its end time
/// and the chat opened on approve.
class FakeRequestsApi extends RentalRequestApi {
  List<IncomingRequest> pending;
  Exception? loadError;
  int? approvedId;
  DateTime? approvedEnd;

  FakeRequestsApi(this.pending, {this.loadError});

  @override
  Future<List<OutgoingRequest>> getOutgoing({required String token}) async => [];

  @override
  Future<List<IncomingRequest>> getIncoming({required String token}) async {
    if (loadError != null) throw loadError!;
    return List.of(pending);
  }

  @override
  Future<String> approveRequest({
    required String token,
    required int requestId,
    required DateTime endTime,
  }) async {
    approvedId = requestId;
    approvedEnd = endTime;
    final chosen = pending.firstWhere((r) => r.requestId == requestId);
    final declined = pending.where((r) => r.listingId == chosen.listingId).length - 1;
    pending = [
      for (final r in pending)
        if (r.listingId != chosen.listingId)
          r
        else if (r.requestId == requestId)
          req(r.requestId, r.listingId, r.listingName, r.borrowerName, r.borrowerErp,
              status: 'approved', endTime: endTime, threadId: 99),
    ];
    return 'Request approved. $declined other request${declined == 1 ? '' : 's'} declined.';
  }
}

/// My Listings for the dashboard test.
class FakeListingApi extends ListingApi {
  int loads = 0;
  @override
  Future<List<Listing>> getMyListings(String token) async {
    loads++;
    return [];
  }
}

Future<void> pumpSection(WidgetTester tester, FakeRequestsApi api, {VoidCallback? onApproved}) async {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: PendingRequestsSection(api: api, onApproved: onApproved),
      ),
    ),
  ));
  await tester.pumpAndSettle();
}

final sample = [
  req(11, 5, 'Lab Coat', 'Sara Ahmed', '23456'),
  req(12, 5, 'Lab Coat', 'Bilal Raza', '34567'),
  req(13, 6, 'Arduino kit', 'Sara Ahmed', '23456'),
];

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({'auth_token': 'tok'}));

  testWidgets('groups requests by item so they can be compared', (tester) async {
    await pumpSection(tester, FakeRequestsApi(List.of(sample)));

    expect(find.byKey(const Key('requests_for_5')), findsOneWidget);
    expect(find.byKey(const Key('requests_for_6')), findsOneWidget);
    expect(find.text('Lab Coat'), findsOneWidget);
    expect(find.text('2 requests'), findsOneWidget);
    expect(find.text('1 request'), findsOneWidget);
    expect(find.text('Sara Ahmed (ERP 23456)'), findsNWidgets(2));
    expect(find.text('Bilal Raza (ERP 34567)'), findsOneWidget);
    expect(find.text('Approve'), findsNWidgets(3));
  });

  testWidgets('no requests shows a friendly message', (tester) async {
    await pumpSection(tester, FakeRequestsApi([]));
    expect(find.text('No requests yet'), findsOneWidget);
  });

  testWidgets('load error shows a message, not a crash', (tester) async {
    await pumpSection(tester, FakeRequestsApi([], loadError: AuthException('boom')));
    expect(find.byKey(const Key('requests_error')), findsOneWidget);
  });

  testWidgets('Approve opens the dialog for that borrower', (tester) async {
    await pumpSection(tester, FakeRequestsApi(List.of(sample)));
    await tester.tap(find.byKey(const Key('approve_12')));
    await tester.pumpAndSettle();

    expect(find.text('Approve request?'), findsOneWidget);
    expect(find.text('Rent "Lab Coat" to Bilal Raza?'), findsOneWidget);
  });

  testWidgets('approving declines the others; the approved one shows who, until when and Chat',
      (tester) async {
    final api = FakeRequestsApi(List.of(sample));
    var approvedCalls = 0;
    await pumpSection(tester, api, onApproved: () => approvedCalls++);

    await tester.tap(find.byKey(const Key('approve_12')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('approve_confirm')));
    await tester.pumpAndSettle();

    expect(api.approvedId, 12);
    expect(api.approvedEnd, isNotNull);
    expect(find.text('Request approved. 1 other request declined.'), findsOneWidget);
    expect(approvedCalls, 1);

    // Lab Coat: Sara's request is gone, Bilal's is approved with a Chat button.
    expect(find.byKey(const Key('request_11')), findsNothing);
    expect(find.byKey(const Key('approve_12')), findsNothing);
    expect(find.text('Rented out'), findsOneWidget);
    expect(find.text('Rented to Bilal Raza (ERP 34567)'), findsOneWidget);
    expect(find.textContaining('Until '), findsOneWidget);
    expect(find.byKey(const Key('chat_12')), findsOneWidget);
    // Arduino kit is untouched.
    expect(find.byKey(const Key('approve_13')), findsOneWidget);
  });

  testWidgets('Chat on an approved request opens the chat with that borrower',
      (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final pushed = _PushObserver();
    await tester.pumpWidget(MaterialApp(
      navigatorObservers: [pushed],
      home: Scaffold(
        body: SingleChildScrollView(
          child: PendingRequestsSection(
            api: FakeRequestsApi([
              req(12, 5, 'Lab Coat', 'Bilal Raza', '34567',
                  status: 'approved', endTime: DateTime(2026, 12, 9, 17), threadId: 42),
            ]),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Until Wed 9 Dec 2026, 5:00 PM'), findsOneWidget);

    await tester.tap(find.byKey(const Key('chat_12')));
    await tester.pump();

    // The page the button pushed is the chat for thread 42.
    final route = pushed.last as MaterialPageRoute;
    final page = route.builder(tester.element(find.byType(Scaffold).first));
    expect(page, isA<ChatScreen>());
    expect((page as ChatScreen).threadId, 42);

    await tester.pumpWidget(const SizedBox()); // close everything (stops the chat's timer)
  });

  testWidgets('dashboard shows Pending requests under My Listings and reloads after approve',
      (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final listingApi = FakeListingApi();
    await tester.pumpWidget(MaterialApp(
      home: MyDashboardScreen(
        api: listingApi,
        requestsApi: FakeRequestsApi([req(11, 5, 'Lab Coat', 'Sara Ahmed', '23456')]),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('My Listings'), findsOneWidget);
    expect(find.text('Requests'), findsOneWidget);
    expect(listingApi.loads, 1);

    await tester.tap(find.byKey(const Key('approve_11')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('approve_confirm')));
    await tester.pumpAndSettle();

    expect(find.text('Rented to Sara Ahmed (ERP 23456)'), findsOneWidget);
    expect(listingApi.loads, 2); // My Listings reloaded (item is Active now)
  });

  testWidgets('after the end time, the owner is told to collect the item', (tester) async {
    await pumpSection(
      tester,
      FakeRequestsApi([
        req(12, 5, 'Lab Coat', 'Bilal Raza', '34567',
            status: 'approved',
            endTime: DateTime.now().subtract(const Duration(hours: 2)),
            threadId: 42),
      ]),
    );
    expect(find.byKey(const Key('collect_12')), findsOneWidget);
    expect(find.textContaining('Collect your item!'), findsOneWidget);
    expect(find.textContaining('Until '), findsNothing);
    expect(find.byKey(const Key('chat_12')), findsOneWidget); // can still chat
  });
}

/// Remembers the last page pushed, so a test can check where a button goes.
class _PushObserver extends NavigatorObserver {
  Route<dynamic>? last;
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => last = route;
}
