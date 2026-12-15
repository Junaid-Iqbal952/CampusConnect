// Tests for SCRUM-70: pending requests expire after 3 days with no reply.
// Uses fake APIs, so the backend does NOT need to be running.
// Run with:  flutter test test/request_expiry_test.dart
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/my_requests_section.dart';
import 'package:frontend/pending_requests_section.dart';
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

OutgoingRequest mine(String status, {DateTime? expiresAt}) => OutgoingRequest(
      requestId: 1,
      listingId: 10,
      listingName: 'Casio calculator',
      listingPhoto: '',
      ownerName: 'Ali Khan',
      status: status,
      requestedAt: DateTime(2026, 12, 10, 9, 0),
      expiresAt: expiresAt,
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

  testWidgets('borrower sees when a pending request expires', (tester) async {
    await pumpPage(tester, MyRequestsSection(
      api: FakeApi(outgoing: [mine('pending', expiresAt: DateTime(2099, 12, 9, 17))]),
    ));

    expect(find.text('Pending'), findsOneWidget);
    expect(find.text('No reply yet · expires Wed 9 Dec 2099, 5:00 PM'), findsOneWidget);
  });

  testWidgets('borrower sees "Expired", not "Rejected"', (tester) async {
    await pumpPage(tester, MyRequestsSection(api: FakeApi(outgoing: [mine('expired')])));

    expect(find.text('Expired'), findsOneWidget);
    expect(find.text('Rejected'), findsNothing);
    expect(find.byKey(const Key('my_expired_1')), findsOneWidget);
    expect(find.byKey(const Key('my_expires_1')), findsNothing);
  });

  testWidgets('owner sees when a request will expire', (tester) async {
    await pumpPage(tester, PendingRequestsSection(
      api: FakeApi(incoming: [
        IncomingRequest(
          requestId: 11,
          listingId: 5,
          listingName: 'Lab Coat',
          listingPhoto: '',
          maxDurationDays: 3,
          borrowerName: 'Sara Ahmed',
          borrowerErp: '23456',
          requestedAt: DateTime(2099, 12, 6, 17),
          expiresAt: DateTime(2099, 12, 9, 17),
        ),
      ]),
    ));

    expect(find.text("Expires Wed 9 Dec 2099, 5:00 PM if you don't reply"), findsOneWidget);
    expect(find.byKey(const Key('approve_11')), findsOneWidget);
  });
}
