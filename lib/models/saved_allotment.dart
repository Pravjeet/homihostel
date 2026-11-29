import 'package:cloud_firestore/cloud_firestore.dart';

/// A copy of who lived where, taken on purpose by the office, so the same
/// allotment can be given again in a later session.
///
/// Kept apart from the enrollment records deliberately. Those follow the
/// student around — vacating a room clears them — whereas this must stay
/// exactly as it was when someone pressed Save.
///
/// Stored as one header document per session,
/// `colleges/{collegeId}/savedAllotments/{id}`, plus one document per hostel
/// under it. Not one per student: reopening a 2,600-bed college then costs a
/// couple of dozen reads instead of 2,600. Not one document for everything
/// either, which would creep towards Firestore's 1 MB limit.
class SavedAllotment {
  /// The session name made safe for a document id.
  final String id;
  final String session;
  final int studentCount;
  final List<SavedHostelSummary> hostels;

  /// Null only for the moment between saving and the server stamping it.
  final DateTime? savedAt;
  final String savedByName;

  const SavedAllotment({
    required this.id,
    required this.session,
    required this.studentCount,
    this.hostels = const [],
    this.savedAt,
    this.savedByName = '',
  });

  /// One save per session, so saving again replaces it. "/" would be read as
  /// a path separator.
  static String idFor(String session) => session.trim().replaceAll('/', '-');

  factory SavedAllotment.fromMap(String id, Map<String, dynamic> m) =>
      SavedAllotment(
        id: id,
        session: m['session'] as String? ?? id,
        studentCount: (m['studentCount'] as num?)?.toInt() ?? 0,
        hostels: [
          for (final h in (m['hostels'] as List?) ?? const [])
            if (h is Map)
              SavedHostelSummary(
                id: h['id'] as String? ?? '',
                name: h['name'] as String? ?? '',
                count: (h['count'] as num?)?.toInt() ?? 0,
              ),
        ],
        savedAt: (m['savedAt'] as Timestamp?)?.toDate(),
        savedByName: m['savedByName'] as String? ?? '',
      );
}

class SavedHostelSummary {
  final String id;
  final String name;
  final int count;

  const SavedHostelSummary({
    required this.id,
    required this.name,
    required this.count,
  });

  Map<String, dynamic> toMap() => {'id': id, 'name': name, 'count': count};
}

/// One student's bed as it stood when the allotment was saved.
class SavedAllotmentEntry {
  final String uid;
  final String name;

  /// Kept so a student who was deleted and imported again — new uid, same
  /// person — is still recognised.
  final String? regNo;

  final String hostelId;
  final String hostelName;
  final String roomId;
  final String roomNumber;

  const SavedAllotmentEntry({
    required this.uid,
    required this.name,
    this.regNo,
    required this.hostelId,
    required this.hostelName,
    required this.roomId,
    required this.roomNumber,
  });

  factory SavedAllotmentEntry.fromMap(
    Map<dynamic, dynamic> m, {
    required String hostelId,
    required String hostelName,
  }) => SavedAllotmentEntry(
    uid: m['uid'] as String? ?? '',
    name: m['name'] as String? ?? 'Unnamed',
    regNo: m['regNo'] as String?,
    hostelId: hostelId,
    hostelName: hostelName,
    roomId: m['roomId'] as String? ?? '',
    roomNumber: m['roomNumber'] as String? ?? m['roomId'] as String? ?? '',
  );

  /// The hostel is not repeated here — it is on the document holding these.
  Map<String, dynamic> toMap() => {
    'uid': uid,
    'name': name,
    'regNo': regNo,
    'roomId': roomId,
    'roomNumber': roomNumber,
  };
}
