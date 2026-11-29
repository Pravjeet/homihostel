import 'dart:convert';
import 'dart:typed_data';

import '../core/identity.dart';
import '../models/app_user.dart';
import '../models/enrollment.dart';

/// The student sheet, written back out with today's details.
///
/// The same columns as the sheet the college imports, in that sheet's order,
/// so the file opens the way the office already knows and can be imported
/// again unchanged: existing students are matched by login and updated.
///
/// Every header here must stay one [analyseImport] recognises — the round
/// trip is pinned in `test/student_export_test.dart`.
const List<String> kExportColumns = [
  'name',
  'registrationNo',
  'email',
  'role',
  'gender',
  'phone',
  'course',
  'year',
  'trade',
  'batch',
  'sem',
  'state',
  'hostel',
  'room',
  'dateOfBirth',
  'bloodGroup',
  'address',
  'guardianName',
  'guardianRelation',
  'guardianPhone',
  'category',
  'religion',
  'admissionYear',
  'motherName',
  'permanentMobile',
  'section',
  'city',
  'pinCode',
  'notes',
];

/// Who counts as a current student for the export: not a Super Admin, not
/// passed out, and holding a resident role. [isResidentRole] is asked rather
/// than a role name, because roles are the college's own data.
List<AppUser> currentStudents(
  Iterable<AppUser> users, {
  required bool Function(String? roleId) isResidentRole,
}) =>
    users
        .where(
          (u) => !u.isSuperAdmin && !u.isGraduated && isResidentRole(u.roleId),
        )
        .toList()
      ..sort(_byRegistrationNo);

int _byRegistrationNo(AppUser a, AppUser b) {
  final ra = a.enrollmentNo?.trim() ?? '';
  final rb = b.enrollmentNo?.trim() ?? '';
  if (ra.isEmpty != rb.isEmpty) return ra.isEmpty ? 1 : -1;
  final byReg = ra.compareTo(rb);
  if (byReg != 0) return byReg;
  return a.name.toLowerCase().compareTo(b.name.toLowerCase());
}

/// One student's row, keyed by column.
///
/// Year and semester come from [enrollment] — this session's record, which
/// promotion keeps up to date — and fall back to the profile only for a
/// student who has none. The profile's own `year` is whatever the import
/// sheet said, and promotion never touches it.
///
/// [hostelLabel] turns a hostel id into the code the sheet uses ("BH-9"),
/// which the importer accepts as well as the full name.
Map<String, String> exportRow(
  AppUser u, {
  Enrollment? enrollment,
  String? Function(String? hostelId, String? hostelName)? hostelLabel,
}) {
  final hostel = u.hostelId == null && u.hostelName == null
      ? null
      : (hostelLabel?.call(u.hostelId, u.hostelName) ?? u.hostelName);
  final year = enrollment?.year.toString() ?? u.year;
  final sem = enrollment?.sem ?? u.sem;
  return {
    'name': u.name,
    'registrationNo': u.enrollmentNo ?? '',
    // A synthetic login address isn't a real email, and writing it out would
    // read as one. The importer rebuilds it from the registration number.
    'email': Identity.isSynthetic(u.email) ? '' : u.email,
    'role': u.roleName ?? '',
    'gender': u.gender ?? '',
    'phone': u.phone ?? '',
    'course': u.course ?? '',
    'year': year ?? '',
    'trade': u.trade ?? '',
    'batch': u.batch ?? '',
    'sem': sem?.toString() ?? '',
    'state': u.state ?? '',
    'hostel': hostel ?? '',
    // A hostel with no room is a real state — assigned to the block, bed not
    // chosen yet — and the importer reads it back the same way.
    'room': u.isAllotted ? (u.roomNumber ?? u.roomId ?? '') : '',
    'dateOfBirth': u.dateOfBirth ?? '',
    'bloodGroup': u.bloodGroup ?? '',
    'address': u.address ?? '',
    'guardianName': u.guardianName ?? '',
    'guardianRelation': u.guardianRelation ?? '',
    'guardianPhone': u.guardianPhone ?? '',
    'category': u.category ?? '',
    'religion': u.religion ?? '',
    'admissionYear': u.admissionYear ?? '',
    'motherName': u.motherName ?? '',
    'permanentMobile': u.permanentMobile ?? '',
    'section': u.section ?? '',
    'city': u.city ?? '',
    'pinCode': u.pinCode ?? '',
    'notes': u.notes ?? '',
  };
}

/// The whole sheet as CSV text, header first, Windows line endings.
String buildStudentCsv(
  Iterable<AppUser> students, {
  Map<String, Enrollment> enrollmentByUid = const {},
  String? Function(String? hostelId, String? hostelName)? hostelLabel,
}) {
  final out = StringBuffer()
    ..write(kExportColumns.map(csvField).join(','))
    ..write('\r\n');
  for (final u in students) {
    final row = exportRow(
      u,
      enrollment: enrollmentByUid[u.uid],
      hostelLabel: hostelLabel,
    );
    out
      ..write(kExportColumns.map((c) => csvField(row[c] ?? '')).join(','))
      ..write('\r\n');
  }
  return out.toString();
}

/// UTF-8 with a byte-order mark: without it Excel opens the file as the
/// local code page and mangles any name or address that isn't plain ASCII.
Uint8List csvBytes(String csv) =>
    Uint8List.fromList([0xEF, 0xBB, 0xBF, ...utf8.encode(csv)]);

/// Quoted only when it has to be: a comma, a quote or a line break.
///
/// A value that Excel would run as a formula (=, +, -, @) is left as it is.
/// Phone numbers in these sheets start with "+91", and prefixing them to
/// defuse formulas would change the data the importer reads back.
String csvField(String value) {
  if (value.contains(RegExp(r'[",\r\n]'))) {
    return '"${value.replaceAll('"', '""')}"';
  }
  return value;
}

/// "students-2026-27-2026-11-29.csv".
String exportFileName({String? session, DateTime? now}) {
  final d = now ?? DateTime.now();
  String two(int n) => n.toString().padLeft(2, '0');
  final date = '${d.year}-${two(d.month)}-${two(d.day)}';
  final s = session?.trim().replaceAll(RegExp(r'[^A-Za-z0-9-]'), '') ?? '';
  return s.isEmpty ? 'students-$date.csv' : 'students-$s-$date.csv';
}
