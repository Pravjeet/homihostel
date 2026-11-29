import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hostel_app/models/app_role.dart';
import 'package:hostel_app/models/app_user.dart';
import 'package:hostel_app/models/enrollment.dart';
import 'package:hostel_app/models/hostel.dart';
import 'package:hostel_app/services/csv_import.dart';
import 'package:hostel_app/services/student_export.dart';

/// The exported sheet must read back through the importer unchanged: same
/// columns, every header understood, each student matched to themselves.
void main() {
  final bh9 = Hostel(id: 'h9', name: 'Some House', code: 'BH-9');
  final studentRole = AppRole(id: 'student', name: 'Student');

  AppUser student({
    String uid = 'u1',
    String reg = '2410910',
    String email = '2410910@homihostel.local',
    String? year = '1',
    String? hostelId = 'h9',
    String? roomId = '204',
    String? address,
    bool graduated = false,
    bool superAdmin = false,
  }) => AppUser(
    uid: uid,
    name: 'Aarav Sharma',
    email: email,
    collegeId: 'c1',
    roleId: superAdmin ? null : 'student',
    roleName: superAdmin ? null : 'Student',
    isSuperAdmin: superAdmin,
    status: graduated ? 'graduated' : 'active',
    enrollmentNo: reg,
    gender: 'Male',
    phone: '+919876543210',
    course: 'UG',
    year: year,
    trade: 'GCS',
    batch: '2024-25',
    address: address,
    hostelId: hostelId,
    hostelName: hostelId == null ? null : 'Some House',
    roomId: roomId,
    roomNumber: roomId,
  );

  Enrollment enrolled(String uid, int year) => Enrollment(
    id: Enrollment.idFor(uid, '2026-27'),
    uid: uid,
    session: '2026-27',
    collegeId: 'c1',
    year: year,
    sem: year * 2 - 1,
    name: 'Aarav Sharma',
  );

  String? label(String? id, String? name) => id == 'h9' ? 'BH-9' : name;

  test('columns match the college sheet, in its order', () {
    expect(kExportColumns.first, 'name');
    expect(kExportColumns.last, 'notes');
    expect(kExportColumns.toSet(), kImportColumns.toSet());
  });

  test('year and semester come from this session, not the profile', () {
    final row = exportRow(
      student(year: '1'),
      enrollment: enrolled('u1', 3),
      hostelLabel: label,
    );
    expect(row['year'], '3');
    expect(row['sem'], '5');
  });

  test('without a session record the profile year is used', () {
    expect(exportRow(student(year: '2'))['year'], '2');
  });

  test('hostel is written as its code, with the current room', () {
    final row = exportRow(student(), hostelLabel: label);
    expect(row['hostel'], 'BH-9');
    expect(row['room'], '204');
  });

  test('a hostel with no bed yet keeps the hostel and leaves room blank', () {
    final row = exportRow(student(roomId: null), hostelLabel: label);
    expect(row['hostel'], 'BH-9');
    expect(row['room'], '');
  });

  test('an unallotted student has neither', () {
    final row = exportRow(student(hostelId: null, roomId: null));
    expect(row['hostel'], '');
    expect(row['room'], '');
  });

  test('a synthetic login is not written out as an email', () {
    expect(exportRow(student())['email'], '');
    expect(
      exportRow(student(email: 'aarav@college.edu'))['email'],
      'aarav@college.edu',
    );
  });

  test('only current students are exported', () {
    final out = currentStudents([
      student(uid: 'a', reg: '2'),
      student(uid: 'b', reg: '1'),
      student(uid: 'gone', reg: '3', graduated: true),
      student(uid: 'admin', reg: '4', superAdmin: true),
    ], isResidentRole: (id) => id == 'student');
    expect(out.map((u) => u.uid), ['b', 'a']);
  });

  test('commas, quotes and line breaks survive', () {
    expect(csvField('plain'), 'plain');
    expect(csvField('Ludhiana, Punjab'), '"Ludhiana, Punjab"');
    expect(csvField('say "hi"'), '"say ""hi"""');
    expect(csvField('a\nb'), '"a\nb"');
    expect(csvField('+919876543210'), '+919876543210');
  });

  test('the file starts with a UTF-8 byte-order mark for Excel', () {
    final bytes = csvBytes('name\r\nÅsa\r\n');
    expect(bytes.take(3), [0xEF, 0xBB, 0xBF]);
    expect(utf8.decode(bytes.skip(3).toList()), 'name\r\nÅsa\r\n');
  });

  test('the export imports back as an update of the same students', () {
    final users = [
      student(address: 'Ludhiana, "Punjab"\nIndia'),
      student(
        uid: 'u2',
        reg: '2410911',
        email: '2410911@homihostel.local',
        roomId: null,
      ),
    ];
    final csv = buildStudentCsv(
      users,
      enrollmentByUid: {'u1': enrolled('u1', 3)},
      hostelLabel: label,
    );
    final table = parseDelimited(utf8.decode(csvBytes(csv).skip(3).toList()));
    expect(table.headers, kExportColumns);

    final plan = analyseImport(
      table: table,
      existingUsers: users,
      roles: [studentRole],
      hostels: [bh9],
      defaultRoleName: 'Student',
    );
    expect(plan.unknownColumns, isEmpty);
    expect(plan.missingColumns, isEmpty);
    expect(plan.updates, 2);
    expect(plan.creates, 0);

    final first = plan.rows.first;
    expect(first.existing?.uid, 'u1');
    expect(first.values['year'], '3');
    expect(first.values['address'], 'Ludhiana, "Punjab"\nIndia');
    expect(first.hostel?.id, 'h9');
    expect(first.roomNumber, '204');
    expect(plan.rows.last.roomNumber, isNull);
  });

  test('file name carries the session and date', () {
    expect(
      exportFileName(session: '2026-27', now: DateTime(2026, 11, 9)),
      'students-2026-27-2026-11-09.csv',
    );
    expect(
      exportFileName(now: DateTime(2026, 1, 2)),
      'students-2026-01-02.csv',
    );
  });
}
