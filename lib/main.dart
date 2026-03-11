import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:audioplayers/audioplayers.dart';
import 'package:dart_pcsc/dart_pcsc.dart';
import 'package:excel/excel.dart' as excel_pkg;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart' hide Card;
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Initialize FFI for desktop SQLite
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  runApp(const NFCAttendanceApp());
}

// ============================================================================
// APP ENTRY POINT
// ============================================================================

class NFCAttendanceApp extends StatelessWidget {
  const NFCAttendanceApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'NFC Attendance System',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: Colors.deepPurple,
          brightness: Brightness.dark,
        ),
        useMaterial3: true,
        textTheme: GoogleFonts.poppinsTextTheme(ThemeData.dark().textTheme),
      ),
      home: const MainScreen(),
    );
  }
}

// ============================================================================
// MODELS
// ============================================================================

class User {
  final String cardId;
  final String name;
  final String department;
  final DateTime createdAt;
  final bool isActive;

  User({
    required this.cardId,
    required this.name,
    required this.department,
    required this.createdAt,
    this.isActive = true,
  });

  factory User.fromMap(Map<String, dynamic> map) {
    return User(
      cardId: map['card_id'] as String,
      name: map['name'] as String,
      department: map['department'] as String,
      createdAt: DateTime.parse(map['created_at'] as String),
      isActive: map['is_active'] == null ? true : (map['is_active'] == 1),
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'card_id': cardId,
      'name': name,
      'department': department,
      'created_at': createdAt.toIso8601String(),
      'is_active': isActive ? 1 : 0,
    };
  }
}

class AttendanceLog {
  final int id;
  final String cardId;
  final DateTime timestamp;
  final String status; // 'IN' or 'OUT'
  final String? userName;
  final String? department;

  AttendanceLog({
    required this.id,
    required this.cardId,
    required this.timestamp,
    required this.status,
    this.userName,
    this.department,
  });

  factory AttendanceLog.fromMap(Map<String, dynamic> map) {
    return AttendanceLog(
      id: map['id'] as int,
      cardId: map['card_id'] as String,
      timestamp: DateTime.parse(map['timestamp'] as String),
      status: map['status'] as String,
      userName: map['user_name'] as String?,
      department: map['department'] as String?,
    );
  }
}

// ============================================================================
// DATABASE SERVICE
// ============================================================================

class DatabaseService {
  static Database? _database;

  static Future<Database> get database async {
    if (_database != null) return _database!;
    _database = await _initDatabase();
    return _database!;
  }

  static Future<Database> _initDatabase() async {
    final Directory appDir = await getApplicationDocumentsDirectory();
    final String dbPath = p.join(appDir.path, 'nfc_attendance.db');

    return await openDatabase(
      dbPath,
      version: 2,
      onCreate: (db, version) async {
        // Create users table with is_active column
        await db.execute('''
          CREATE TABLE users (
            card_id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            department TEXT NOT NULL,
            created_at TEXT NOT NULL,
            is_active INTEGER NOT NULL DEFAULT 1
          )
        ''');

        // Create logs table
        await db.execute('''
          CREATE TABLE logs (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            card_id TEXT NOT NULL,
            timestamp TEXT NOT NULL,
            status TEXT NOT NULL,
            FOREIGN KEY (card_id) REFERENCES users (card_id)
          )
        ''');

        // Insert demo users
        await db.insert('users', {
          'card_id': '04A5B2C3',
          'name': 'Sardor Alimov',
          'department': 'IT Bo\'limi',
          'created_at': DateTime.now().toIso8601String(),
        });
        await db.insert('users', {
          'card_id': '04D6E7F8',
          'name': 'Dilnoza Karimova',
          'department': 'HR Bo\'limi',
          'created_at': DateTime.now().toIso8601String(),
        });
        await db.insert('users', {
          'card_id': '04112233',
          'name': 'Jasur Toshmatov',
          'department': 'Moliya Bo\'limi',
          'created_at': DateTime.now().toIso8601String(),
        });
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        // Migration from version 1 to 2 - add is_active column
        if (oldVersion < 2) {
          await db.execute(
            'ALTER TABLE users ADD COLUMN is_active INTEGER NOT NULL DEFAULT 1',
          );
        }
      },
    );
  }

  static Future<User?> getUserByCardId(String cardId) async {
    final db = await database;
    final List<Map<String, dynamic>> result = await db.query(
      'users',
      where: 'card_id = ?',
      whereArgs: [cardId],
    );
    if (result.isEmpty) return null;
    return User.fromMap(result.first);
  }

  static Future<bool> cardExists(String cardId) async {
    final user = await getUserByCardId(cardId);
    return user != null;
  }

  static Future<void> insertUser(User user) async {
    final db = await database;
    await db.insert('users', user.toMap());
  }

  static Future<List<User>> getAllUsers() async {
    final db = await database;
    final List<Map<String, dynamic>> result = await db.query('users');
    return result.map((map) => User.fromMap(map)).toList();
  }

  static Future<void> deactivateUser(String cardId) async {
    final db = await database;
    await db.update(
      'users',
      {'is_active': 0},
      where: 'card_id = ?',
      whereArgs: [cardId],
    );
  }

  static Future<void> insertLog(String cardId, String status) async {
    final db = await database;
    await db.insert('logs', {
      'card_id': cardId,
      'timestamp': DateTime.now().toIso8601String(),
      'status': status,
    });
  }

  /// Get the last log for a user (any day) - returns map with status and timestamp
  static Future<Map<String, dynamic>?> getLastLog(String cardId) async {
    final db = await database;
    final List<Map<String, dynamic>> result = await db.query(
      'logs',
      where: 'card_id = ?',
      whereArgs: [cardId],
      orderBy: 'timestamp DESC',
      limit: 1,
    );

    if (result.isEmpty) return null;
    return result.first;
  }

  /// Determine the next status based on multi-entry logic
  /// Returns 'IN' or 'OUT' based on the last log
  static Future<String> determineNextStatus(String cardId) async {
    final lastLog = await getLastLog(cardId);

    if (lastLog == null) {
      // No previous logs - first time, so IN
      return 'IN';
    }

    final lastTimestamp = DateTime.parse(lastLog['timestamp'] as String);
    final lastStatus = lastLog['status'] as String;
    final now = DateTime.now();

    // Check if last log was on a previous day
    final lastLogDate = DateTime(
      lastTimestamp.year,
      lastTimestamp.month,
      lastTimestamp.day,
    );
    final todayDate = DateTime(now.year, now.month, now.day);

    if (lastLogDate.isBefore(todayDate)) {
      // Last log was on a previous day - force IN (new shift)
      return 'IN';
    }

    // Same day - toggle status
    return lastStatus == 'IN' ? 'OUT' : 'IN';
  }

  /// Get today's last status for a user (for display purposes)
  static Future<String?> getTodayLastStatus(String cardId) async {
    final db = await database;
    final today = DateTime.now();
    final startOfDay = DateTime(today.year, today.month, today.day);

    final List<Map<String, dynamic>> result = await db.query(
      'logs',
      where: 'card_id = ? AND timestamp >= ?',
      whereArgs: [cardId, startOfDay.toIso8601String()],
      orderBy: 'timestamp DESC',
      limit: 1,
    );

    if (result.isEmpty) return null;
    return result.first['status'] as String;
  }

  /// Get the last IN time for a user today (for calculating working duration)
  static Future<DateTime?> getLastCheckInTime(String cardId) async {
    final db = await database;
    final today = DateTime.now();
    final startOfDay = DateTime(today.year, today.month, today.day);

    final List<Map<String, dynamic>> result = await db.query(
      'logs',
      where: 'card_id = ? AND timestamp >= ? AND status = ?',
      whereArgs: [cardId, startOfDay.toIso8601String(), 'KIRDI'],
      orderBy: 'timestamp DESC',
      limit: 1,
    );

    if (result.isEmpty) return null;
    return DateTime.parse(result.first['timestamp'] as String);
  }

  /// Get total working time today for a user (sum of all IN-OUT periods)
  static Future<Duration> getTotalWorkingTimeToday(String cardId) async {
    final db = await database;
    final today = DateTime.now();
    final startOfDay = DateTime(today.year, today.month, today.day);

    final List<Map<String, dynamic>> logs = await db.query(
      'logs',
      where: 'card_id = ? AND timestamp >= ?',
      whereArgs: [cardId, startOfDay.toIso8601String()],
      orderBy: 'timestamp ASC',
    );

    Duration totalTime = Duration.zero;
    DateTime? lastInTime;

    for (final log in logs) {
      final status = log['status'] as String;
      final timestamp = DateTime.parse(log['timestamp'] as String);

      if (status == 'KIRDI') {
        lastInTime = timestamp;
      } else if (status == 'CHIQDI' && lastInTime != null) {
        totalTime += timestamp.difference(lastInTime);
        lastInTime = null;
      }
    }

    // If currently KIRDI, add time until now
    if (lastInTime != null) {
      totalTime += DateTime.now().difference(lastInTime);
    }

    return totalTime;
  }

  /// Get current session duration (time since last IN)
  static Future<Duration?> getCurrentSessionDuration(String cardId) async {
    final lastInTime = await getLastCheckInTime(cardId);
    if (lastInTime == null) return null;

    // Check if user is currently KIRDI
    final lastStatus = await getTodayLastStatus(cardId);
    if (lastStatus != 'KIRDI') return null;

    return DateTime.now().difference(lastInTime);
  }

  /// Get session duration (time between last KIRDI and CHIQDI)
  static Future<Duration?> getSessionDuration(String cardId) async {
    final db = await database;
    final today = DateTime.now();
    final startOfDay = DateTime(today.year, today.month, today.day);

    final logs = await db.query(
      'logs',
      where: 'card_id = ? AND timestamp >= ?',
      whereArgs: [cardId, startOfDay.toIso8601String()],
      orderBy: 'timestamp DESC',
      limit: 2,
    );

    if (logs.length < 2) return null;

    final lastLog = logs[0];
    final previousLog = logs[1];

    // Check if last is CHIQDI and previous is KIRDI
    if (lastLog['status'] == 'CHIQDI' && previousLog['status'] == 'KIRDI') {
      final outTime = DateTime.parse(lastLog['timestamp'] as String);
      final inTime = DateTime.parse(previousLog['timestamp'] as String);
      return outTime.difference(inTime);
    }

    return null;
  }

  // Keep old method for backward compatibility but use new logic
  static Future<String?> getLastStatus(String cardId) async {
    return await getTodayLastStatus(cardId);
  }

  /// Get all users who are currently IN (working) with their session duration
  static Future<List<Map<String, dynamic>>> getCurrentlyInUsers() async {
    // Get all users
    final users = await getAllUsers();
    final List<Map<String, dynamic>> currentlyIn = [];

    for (final user in users) {
      final lastStatus = await getTodayLastStatus(user.cardId);
      // Check for 'KIRDI' not 'IN'
      if (lastStatus == 'KIRDI') {
        final sessionDuration = await getCurrentSessionDuration(user.cardId);
        final totalTime = await getTotalWorkingTimeToday(user.cardId);
        currentlyIn.add({
          'user': user,
          'sessionDuration': sessionDuration ?? Duration.zero,
          'totalTime': totalTime,
        });
      }
    }

    return currentlyIn;
  }

  /// Get count of users currently IN
  static Future<int> getCurrentlyInCount() async {
    final users = await getCurrentlyInUsers();
    return users.length;
  }

  static Future<List<AttendanceLog>> getTodayLogs({int limit = 50}) async {
    final db = await database;
    final today = DateTime.now();
    final startOfDay = DateTime(today.year, today.month, today.day);

    final List<Map<String, dynamic>> result = await db.rawQuery(
      '''
      SELECT logs.*, users.name as user_name, users.department
      FROM logs
      LEFT JOIN users ON logs.card_id = users.card_id
      WHERE logs.timestamp >= ?
      ORDER BY logs.timestamp DESC
      LIMIT ?
    ''',
      [startOfDay.toIso8601String(), limit],
    );

    return result.map((map) => AttendanceLog.fromMap(map)).toList();
  }

  static Future<Map<String, int>> getTodayStats() async {
    final db = await database;
    final today = DateTime.now();
    final startOfDay = DateTime(today.year, today.month, today.day);

    final inResult = await db.rawQuery(
      '''
      SELECT COUNT(*) as count FROM logs 
      WHERE status = 'KIRDI' AND timestamp >= ?
    ''',
      [startOfDay.toIso8601String()],
    );

    final outResult = await db.rawQuery(
      '''
      SELECT COUNT(*) as count FROM logs 
      WHERE status = 'CHIQDI' AND timestamp >= ?
    ''',
      [startOfDay.toIso8601String()],
    );

    return {
      'in': (inResult.first['count'] as int?) ?? 0,
      'out': (outResult.first['count'] as int?) ?? 0,
    };
  }

  /// Get report data with filtering - Calculates total working hours from all IN-OUT intervals
  static Future<List<Map<String, dynamic>>> getReportData({
    String? userId,
    DateTime? startDate,
    DateTime? endDate,
  }) async {
    final db = await database;

    String whereClause = '1=1';
    List<dynamic> whereArgs = [];

    if (userId != null && userId.isNotEmpty) {
      whereClause += ' AND logs.card_id = ?';
      whereArgs.add(userId);
    }

    if (startDate != null) {
      whereClause += ' AND logs.timestamp >= ?';
      whereArgs.add(startDate.toIso8601String());
    }

    if (endDate != null) {
      whereClause += ' AND logs.timestamp <= ?';
      whereArgs.add(endDate.toIso8601String());
    }

    // Get all logs ordered by time
    final logsResult = await db.rawQuery('''
      SELECT 
        users.name,
        users.card_id,
        logs.timestamp,
        logs.status,
        DATE(logs.timestamp) as date
      FROM logs
      INNER JOIN users ON logs.card_id = users.card_id
      WHERE $whereClause
      ORDER BY users.card_id, logs.timestamp ASC
    ''', whereArgs);

    // Group logs by user and date
    final Map<String, Map<String, dynamic>> groupedLogs = {};

    for (final log in logsResult) {
      final cardId = log['card_id'] as String;
      final date = log['date'] as String;
      final key = '$cardId-$date';

      if (!groupedLogs.containsKey(key)) {
        groupedLogs[key] = {
          'name': log['name'] as String,
          'card_id': cardId,
          'date': date,
          'logs': <Map<String, dynamic>>[],
        };
      }

      (groupedLogs[key]!['logs'] as List<Map<String, dynamic>>).add({
        'timestamp': DateTime.parse(log['timestamp'] as String),
        'status': log['status'] as String,
      });
    }

    // Calculate total working time for each day
    final List<Map<String, dynamic>> reportData = [];

    for (final entry in groupedLogs.values) {
      final logs = entry['logs'] as List<Map<String, dynamic>>;

      DateTime? firstIn;
      DateTime? lastOut;
      Duration totalDuration = Duration.zero;
      DateTime? currentInTime;

      for (final log in logs) {
        final timestamp = log['timestamp'] as DateTime;
        final status = log['status'] as String;

        if (status == 'KIRDI') {
          currentInTime = timestamp;
          firstIn ??= timestamp; // Set first in time
        } else if (status == 'CHIQDI' && currentInTime != null) {
          totalDuration += timestamp.difference(currentInTime);
          lastOut = timestamp; // Update last out time
          currentInTime = null;
        }
      }

      // If still checked in, add time until now
      if (currentInTime != null) {
        totalDuration += DateTime.now().difference(currentInTime);
      }

      reportData.add({
        'name': entry['name'],
        'card_id': entry['card_id'],
        'date': entry['date'],
        'first_in': firstIn,
        'last_out': lastOut,
        'work_duration': totalDuration,
      });
    }

    // Sort by date descending
    reportData.sort((a, b) {
      final dateA = a['date'] as String;
      final dateB = b['date'] as String;
      return dateB.compareTo(dateA);
    });

    return reportData;
  }
}

// ============================================================================
// NFC SERVICE
// ============================================================================

class NFCService {
  Context? _context;
  Card? _card;
  bool _isPolling = false;
  bool _isConnected = false;
  String? _connectedReaderName;
  Timer? _heartbeatTimer;

  final StreamController<bool> _connectionController =
      StreamController<bool>.broadcast();
  Stream<bool> get connectionStream => _connectionController.stream;
  bool get isConnected => _isConnected;
  String? get connectedReaderName => _connectedReaderName;

  /// Initialize PCSC context and start heartbeat monitoring
  Future<void> initialize() async {
    await _establishContext();
    _startHeartbeat();
  }

  /// Establish PCSC context with comprehensive error handling
  Future<bool> _establishContext() async {
    try {
      if (_context != null) {
        try {
          await _context!.release();
        } catch (_) {}
      }
      _context = Context(Scope.user);
      await _context!.establish();
      return true;
    } catch (e) {
      debugPrint('PCSC context failed: $e');
      _context = null;
      _updateConnectionStatus(false, null);
      return false;
    }
  }

  /// Start heartbeat - checks reader every 2 seconds
  void _startHeartbeat() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = Timer.periodic(
      const Duration(seconds: 2),
      (_) => _checkReaderConnection(),
    );
    _checkReaderConnection(); // Initial check
  }

  /// Check reader connection status with error handling
  Future<void> _checkReaderConnection() async {
    try {
      // Re-establish context if null
      if (_context == null) {
        final success = await _establishContext();
        if (!success) {
          _updateConnectionStatus(false, null);
          return;
        }
      }

      final readers = await _context!.listReaders();

      // Look for ACR122U specifically
      String? acr122uReader;
      for (final reader in readers) {
        final upperReader = reader.toUpperCase();
        if (upperReader.contains('ACR122') || upperReader.contains('ACS')) {
          acr122uReader = reader;
          break;
        }
      }

      if (acr122uReader != null) {
        _updateConnectionStatus(true, acr122uReader);
      } else if (readers.isNotEmpty) {
        _updateConnectionStatus(true, readers.first);
      } else {
        _updateConnectionStatus(false, null);
      }
    } catch (e) {
      debugPrint('Heartbeat check failed: $e');
      _context = null;
      _updateConnectionStatus(false, null);
    }
  }

  /// Update connection status and notify listeners
  void _updateConnectionStatus(bool connected, String? readerName) {
    final statusChanged =
        _isConnected != connected || _connectedReaderName != readerName;

    _isConnected = connected;
    _connectedReaderName = readerName;

    if (statusChanged) {
      _connectionController.add(connected);
      debugPrint(
        'Reader: ${connected ? "CONNECTED" : "DISCONNECTED"} - $readerName',
      );
    }
  }

  Future<List<String>> getReaders() async {
    if (_context == null) await _establishContext();
    if (_context == null) return [];

    try {
      return await _context!.listReaders();
    } catch (e) {
      debugPrint('List readers failed: $e');
      _context = null;
      _updateConnectionStatus(false, null);
      return [];
    }
  }

  Future<String?> readCardUid(String readerName) async {
    if (_context == null || !_isConnected) return null;

    try {
      _card = await _context!.connect(
        readerName,
        ShareMode.shared,
        Protocol.any,
      );

      final Uint8List getUidCommand = Uint8List.fromList([
        0xFF,
        0xCA,
        0x00,
        0x00,
        0x00,
      ]);

      final response = await _card!.transmit(getUidCommand);

      if (response.length >= 2) {
        final uid = response.sublist(0, response.length - 2);
        final uidHex = uid
            .map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase())
            .join('');

        try {
          await _card!.disconnect(Disposition.leaveCard);
        } catch (_) {}
        _card = null;

        return uidHex;
      }
    } catch (e) {
      debugPrint('Read card failed: $e');
      final errorStr = e.toString().toLowerCase();
      if (errorStr.contains('no smartcard') ||
          errorStr.contains('scard_e_no_smartcard')) {
        // Normal - card not present
      } else if (errorStr.contains('scard_e_no_service') ||
          errorStr.contains('invalid handle')) {
        _context = null;
        _updateConnectionStatus(false, null);
      }
    }
    return null;
  }

  Stream<String> pollForCards(
    String readerName, {
    Duration interval = const Duration(milliseconds: 500),
  }) async* {
    _isPolling = true;
    String? lastSeenUid;

    while (_isPolling) {
      if (!_isConnected) {
        await Future.delayed(interval);
        continue;
      }

      try {
        final uid = await readCardUid(readerName);

        if (uid != null && uid.isNotEmpty) {
          // Only yield if this is a NEW card (edge detection)
          if (lastSeenUid != uid) {
            lastSeenUid = uid;
            yield uid;
            // Wait a bit after yielding to prevent rapid re-scans
            await Future.delayed(const Duration(milliseconds: 1000));
          }
        } else {
          // Card removed - reset lastSeenUid
          lastSeenUid = null;
        }
      } catch (e) {
        debugPrint('Poll error: $e');
        lastSeenUid = null; // Reset on error
      }
      await Future.delayed(interval);
    }
  }

  void stopPolling() {
    _isPolling = false;
  }

  Future<void> dispose() async {
    _heartbeatTimer?.cancel();
    stopPolling();
    if (_card != null) {
      try {
        await _card!.disconnect(Disposition.leaveCard);
      } catch (_) {}
    }
    if (_context != null) {
      try {
        await _context!.release();
      } catch (_) {}
    }
    _connectionController.close();
  }
}

// ============================================================================
// AUDIO SERVICE
// ============================================================================

class AudioService {
  final AudioPlayer _successPlayer = AudioPlayer();
  final AudioPlayer _errorPlayer = AudioPlayer();

  Future<void> playSuccess() async {
    try {
      await _successPlayer.play(AssetSource('sounds/success.mp3'));
    } catch (e) {
      debugPrint('Success sound not available: $e');
    }
  }

  Future<void> playError() async {
    try {
      await _errorPlayer.play(AssetSource('sounds/error.mp3'));
    } catch (e) {
      debugPrint('Error sound not available: $e');
    }
  }

  void dispose() {
    _successPlayer.dispose();
    _errorPlayer.dispose();
  }
}

// ============================================================================
// GLASSMORPHISM WIDGETS
// ============================================================================

class GlassContainer extends StatelessWidget {
  final Widget child;
  final double? width;
  final double? height;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final double borderRadius;
  final double blur;
  final Color? backgroundColor;
  final Gradient? gradient;

  const GlassContainer({
    super.key,
    required this.child,
    this.width,
    this.height,
    this.padding,
    this.margin,
    this.borderRadius = 20,
    this.blur = 10,
    this.backgroundColor,
    this.gradient,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      height: height,
      margin: margin,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(borderRadius),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
          child: Container(
            padding: padding,
            decoration: BoxDecoration(
              gradient:
                  gradient ??
                  LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      Colors.white.withValues(alpha: 0.15),
                      Colors.white.withValues(alpha: 0.05),
                    ],
                  ),
              borderRadius: BorderRadius.circular(borderRadius),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.2),
                width: 1.5,
              ),
              color: backgroundColor ?? Colors.black.withValues(alpha: 0.1),
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

class GlassButton extends StatelessWidget {
  final VoidCallback? onPressed;
  final Widget child;
  final bool isSelected;
  final EdgeInsetsGeometry? padding;

  const GlassButton({
    super.key,
    this.onPressed,
    required this.child,
    this.isSelected = false,
    this.padding,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding:
              padding ??
              const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          decoration: BoxDecoration(
            color: isSelected
                ? Colors.white.withValues(alpha: 0.2)
                : Colors.white.withValues(alpha: 0.05),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: isSelected
                  ? Colors.white.withValues(alpha: 0.4)
                  : Colors.white.withValues(alpha: 0.1),
            ),
          ),
          child: child,
        ),
      ),
    );
  }
}

// ============================================================================
// ANIMATED WIDGETS
// ============================================================================

class PulsingCircle extends StatefulWidget {
  final double size;
  final Color color;
  final Widget? child;

  const PulsingCircle({
    super.key,
    this.size = 200,
    this.color = Colors.deepPurple,
    this.child,
  });

  @override
  State<PulsingCircle> createState() => _PulsingCircleState();
}

class _PulsingCircleState extends State<PulsingCircle>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _scaleAnimation;
  late Animation<double> _opacityAnimation;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      duration: const Duration(milliseconds: 2000),
      vsync: this,
    )..repeat();

    _scaleAnimation = Tween<double>(
      begin: 1.0,
      end: 1.3,
    ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeOut));

    _opacityAnimation = Tween<double>(
      begin: 0.6,
      end: 0.0,
    ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeOut));
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: widget.size * 1.5,
      height: widget.size * 1.5,
      child: Stack(
        alignment: Alignment.center,
        children: [
          // Pulsing rings
          AnimatedBuilder(
            animation: _controller,
            builder: (context, child) {
              return Transform.scale(
                scale: _scaleAnimation.value,
                child: Container(
                  width: widget.size,
                  height: widget.size,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: widget.color.withValues(
                        alpha: _opacityAnimation.value,
                      ),
                      width: 3,
                    ),
                  ),
                ),
              );
            },
          ),
          // Main circle
          Container(
            width: widget.size,
            height: widget.size,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  widget.color.withValues(alpha: 0.5),
                  widget.color.withValues(alpha: 0.3),
                ],
              ),
              border: Border.all(color: Colors.white30, width: 3),
              boxShadow: [
                BoxShadow(
                  color: widget.color.withValues(alpha: 0.3),
                  blurRadius: 30,
                  spreadRadius: 10,
                ),
              ],
            ),
            child: widget.child,
          ),
        ],
      ),
    );
  }
}

class AnimatedStatusText extends StatefulWidget {
  final String text;
  final TextStyle? style;

  const AnimatedStatusText({super.key, required this.text, this.style});

  @override
  State<AnimatedStatusText> createState() => _AnimatedStatusTextState();
}

class _AnimatedStatusTextState extends State<AnimatedStatusText>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _animation;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      duration: const Duration(milliseconds: 1500),
      vsync: this,
    )..repeat(reverse: true);

    _animation = Tween<double>(
      begin: 0.4,
      end: 1.0,
    ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeInOut));
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _animation,
      builder: (context, child) {
        return Opacity(
          opacity: _animation.value,
          child: Text(
            widget.text,
            style: widget.style,
            textAlign: TextAlign.center,
          ),
        );
      },
    );
  }
}

// ============================================================================
// WELCOME DIALOG OVERLAY
// ============================================================================

class WelcomeOverlay extends StatefulWidget {
  final User user;
  final String status;
  final Duration? sessionDuration;
  final VoidCallback onDismiss;

  const WelcomeOverlay({
    super.key,
    required this.user,
    required this.status,
    this.sessionDuration,
    required this.onDismiss,
  });

  @override
  State<WelcomeOverlay> createState() => _WelcomeOverlayState();
}

class _WelcomeOverlayState extends State<WelcomeOverlay>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _scaleAnimation;
  late Animation<double> _opacityAnimation;
  Duration? _totalWorkingTime;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      duration: const Duration(milliseconds: 300),
      vsync: this,
    );

    _scaleAnimation = Tween<double>(
      begin: 0.8,
      end: 1.0,
    ).animate(CurvedAnimation(parent: _controller, curve: Curves.elasticOut));

    _opacityAnimation = Tween<double>(
      begin: 0.0,
      end: 1.0,
    ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeOut));

    _controller.forward();

    // Use provided session duration
    if (widget.sessionDuration != null) {
      _totalWorkingTime = widget.sessionDuration;
    }

    // Auto-close after 3 seconds
    Future.delayed(const Duration(seconds: 3), () {
      if (mounted) {
        _controller.reverse().then((_) => widget.onDismiss());
      }
    });
  }

  // Remove _loadWorkingTime method as we now use the parameter

  String _formatDuration(Duration duration) {
    final hours = duration.inHours;
    final minutes = duration.inMinutes.remainder(60);
    if (hours > 0) {
      return '$hours soat $minutes daqiqa';
    }
    return '$minutes daqiqa';
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isIn = widget.status == 'IN';
    final color = isIn ? Colors.green : Colors.orange;

    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        return Opacity(
          opacity: _opacityAnimation.value,
          child: Container(
            color: Colors.black.withValues(alpha: 0.7),
            child: Center(
              child: Transform.scale(
                scale: _scaleAnimation.value,
                child: GlassContainer(
                  width: 420,
                  padding: const EdgeInsets.all(40),
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      color.withValues(alpha: 0.3),
                      color.withValues(alpha: 0.1),
                    ],
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // Status Icon
                      Container(
                        width: 100,
                        height: 100,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: color.withValues(alpha: 0.2),
                          border: Border.all(color: color, width: 3),
                        ),
                        child: Icon(
                          isIn ? Icons.login : Icons.logout,
                          size: 50,
                          color: color,
                        ),
                      ),
                      const SizedBox(height: 24),

                      // Welcome Text
                      Text(
                        isIn ? 'Xush kelibsiz!' : 'Xayr!',
                        style: GoogleFonts.poppins(
                          fontSize: 32,
                          fontWeight: FontWeight.bold,
                          color: Colors.white,
                        ),
                      ),
                      const SizedBox(height: 12),

                      // User Name
                      Text(
                        widget.user.name,
                        style: GoogleFonts.poppins(
                          fontSize: 24,
                          fontWeight: FontWeight.w500,
                          color: Colors.white,
                        ),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 8),

                      // Department Badge
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: color.withValues(alpha: 0.3),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Text(
                          widget.user.department,
                          style: GoogleFonts.poppins(
                            fontSize: 14,
                            color: Colors.white,
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),

                      // Time
                      Text(
                        DateFormat('HH:mm').format(DateTime.now()),
                        style: GoogleFonts.poppins(
                          fontSize: 20,
                          color: Colors.white70,
                        ),
                      ),

                      // Show working time when checking out
                      if (!isIn && _totalWorkingTime != null) ...[
                        const SizedBox(height: 16),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 20,
                            vertical: 12,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.blue.withValues(alpha: 0.2),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: Colors.blue.withValues(alpha: 0.3),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.timer,
                                color: Colors.blue,
                                size: 20,
                              ),
                              const SizedBox(width: 8),
                              Text(
                                'Bugun ishlangan: ${_formatDuration(_totalWorkingTime!)}',
                                style: GoogleFonts.poppins(
                                  fontSize: 14,
                                  color: Colors.white,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

// ============================================================================
// COOLDOWN WARNING DIALOG
// ============================================================================

class CooldownWarningDialog extends StatelessWidget {
  final String userName;
  final int minutes;
  final int seconds;

  const CooldownWarningDialog({
    super.key,
    required this.userName,
    required this.minutes,
    required this.seconds,
  });

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.transparent,
      child: GlassContainer(
        width: 400,
        padding: const EdgeInsets.all(32),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Colors.orange.withValues(alpha: 0.3),
            Colors.red.withValues(alpha: 0.2),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Warning Icon
            Container(
              width: 80,
              height: 80,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Colors.orange.withValues(alpha: 0.2),
                border: Border.all(color: Colors.orange, width: 3),
              ),
              child: const Icon(
                Icons.warning_amber,
                size: 40,
                color: Colors.orange,
              ),
            ),
            const SizedBox(height: 20),

            // Warning Title
            Text(
              'Iltimos, biroz kuting!',
              style: GoogleFonts.poppins(
                fontSize: 24,
                fontWeight: FontWeight.bold,
                color: Colors.white,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),

            // User Name
            Text(
              userName,
              style: GoogleFonts.poppins(
                fontSize: 18,
                fontWeight: FontWeight.w500,
                color: Colors.white70,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),

            // Message
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.2),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                'Siz hozirgina kirgan/chiqqansiz.\nQayta scan qilish uchun yana $minutes daqiqa $seconds soniya kuting.',
                style: GoogleFonts.poppins(
                  fontSize: 14,
                  color: Colors.white,
                  height: 1.5,
                ),
                textAlign: TextAlign.center,
              ),
            ),
            const SizedBox(height: 24),

            // Close Button
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: () => Navigator.of(context).pop(),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.orange,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                child: Text(
                  'Tushunarli',
                  style: GoogleFonts.poppins(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ============================================================================
// MAIN SCREEN WITH NAVIGATION
// ============================================================================

class MainScreen extends StatefulWidget {
  const MainScreen({super.key});

  @override
  State<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends State<MainScreen> {
  int _selectedIndex = 0;
  final NFCService _nfcService = NFCService();
  final AudioService _audioService = AudioService();

  List<String> _readers = [];
  String? _selectedReader;
  StreamSubscription<String>? _cardSubscription;
  StreamSubscription<bool>? _connectionSubscription;

  bool _isReaderConnected = false;

  // Cooldown map: cardId -> last scan timestamp
  final Map<String, DateTime> _lastScanTimes = {};
  static const Duration _cooldownTime = Duration(
    minutes: 5,
  ); // 5 minute cooldown

  // Overlay state
  User? _overlayUser;
  String? _overlayStatus;
  Duration? _overlayDuration;

  @override
  void initState() {
    super.initState();
    _initializeServices();
  }

  Future<void> _initializeServices() async {
    await DatabaseService.database;
    await _nfcService.initialize();

    _connectionSubscription = _nfcService.connectionStream.listen((connected) {
      setState(() {
        _isReaderConnected = connected;
        // Auto-update selected reader when connection changes
        if (connected && _nfcService.connectedReaderName != null) {
          _selectedReader = _nfcService.connectedReaderName;
          // Auto-start listening when reader reconnects
          if (_selectedIndex == 0 && _cardSubscription == null) {
            _startListening();
          }
        }
      });
    });

    // Initial reader check
    _readers = await _nfcService.getReaders();
    final connectedReader = _nfcService.connectedReaderName;

    setState(() {
      _isReaderConnected = _nfcService.isConnected;
      if (connectedReader != null) {
        _selectedReader = connectedReader;
        if (_selectedIndex == 0) {
          _startListening();
        }
      } else if (_readers.isNotEmpty) {
        _selectedReader = _readers.first;
      }
    });
  }

  void _startListening() {
    // Only poll when on Dashboard (index 0)
    if (_selectedIndex != 0) return;

    // Use connected reader name from service, fallback to selected
    final readerToUse = _nfcService.connectedReaderName ?? _selectedReader;
    if (readerToUse == null) return;

    _selectedReader = readerToUse;

    _cardSubscription?.cancel();
    _cardSubscription = _nfcService
        .pollForCards(readerToUse)
        .listen(_onCardScanned);
  }

  void _stopListening() {
    _cardSubscription?.cancel();
    _cardSubscription = null;
  }

  void _switchToView(int index) {
    if (_selectedIndex == index) return;

    setState(() {
      _selectedIndex = index;
    });

    // Control polling based on view
    if (index == 0) {
      // Dashboard - start polling
      _startListening();
    } else {
      // Other views - stop polling (Registration has its own)
      _stopListening();
    }
  }

  Future<void> _onCardScanned(String cardId) async {
    // Look up user first
    final user = await DatabaseService.getUserByCardId(cardId);

    if (user == null) {
      // Unknown card
      await _audioService.playError();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Noma\'lum karta: $cardId'),
            backgroundColor: Colors.red.shade700,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
      return;
    }

    // Check cooldown (5 minutes)
    final now = DateTime.now();
    final lastScan = _lastScanTimes[cardId];

    if (lastScan != null && now.difference(lastScan) < _cooldownTime) {
      // Too fast! Show warning
      final remainingTime = _cooldownTime - now.difference(lastScan);
      final minutes = remainingTime.inMinutes;
      final seconds = remainingTime.inSeconds.remainder(60);

      await _audioService.playError();

      if (mounted) {
        _showCooldownWarning(user.name, minutes, seconds);
      }

      debugPrint(
        'Card $cardId in cooldown (${remainingTime.inSeconds}s remaining)',
      );
      return;
    }

    // Determine status using multi-day logic
    final newStatus = await DatabaseService.determineNextStatus(cardId);

    // Insert log
    await DatabaseService.insertLog(cardId, newStatus);

    // Update last scan time AFTER successful log
    _lastScanTimes[cardId] = now;

    // Get session duration if checking out
    Duration? sessionDuration;
    if (newStatus == 'CHIQDI') {
      sessionDuration = await DatabaseService.getSessionDuration(cardId);
    }

    // Play success sound
    await _audioService.playSuccess();

    // Show overlay
    setState(() {
      _overlayUser = user;
      _overlayStatus = newStatus;
      _overlayDuration = sessionDuration;
    });
  }

  void _showCooldownWarning(String userName, int minutes, int seconds) {
    showDialog(
      context: context,
      barrierDismissible: true,
      builder: (context) => CooldownWarningDialog(
        userName: userName,
        minutes: minutes,
        seconds: seconds,
      ),
    );
  }

  void _dismissOverlay() {
    setState(() {
      _overlayUser = null;
      _overlayStatus = null;
      _overlayDuration = null;
    });
  }

  // Demo scan for testing without NFC reader
  Future<void> _performDemoScan() async {
    // Demo card IDs - rotate through them
    final demoCardIds = ['04A5B2C3', '04D6E7F8', '04112233'];
    final randomIndex = DateTime.now().millisecond % demoCardIds.length;
    final cardId = demoCardIds[randomIndex];

    // Simulate card scan
    await _onCardScanned(cardId);
  }

  void _onReaderChanged(String? reader) {
    setState(() {
      _selectedReader = reader;
    });
    _startListening();
  }

  @override
  void dispose() {
    _cardSubscription?.cancel();
    _connectionSubscription?.cancel();
    _nfcService.dispose();
    _audioService.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Stack(
        children: [
          // Background
          _buildBackground(),

          // Main Layout
          SafeArea(
            child: Row(
              children: [
                // Sidebar Navigation
                _buildSidebar(),

                // Main Content
                Expanded(
                  child: IndexedStack(
                    index: _selectedIndex,
                    children: [
                      DashboardView(
                        isReaderConnected: _isReaderConnected,
                        readers: _readers,
                        selectedReader: _selectedReader,
                        onReaderChanged: _onReaderChanged,
                        onDemoScan: _performDemoScan,
                      ),
                      RegistrationView(
                        nfcService: _nfcService,
                        selectedReader: _selectedReader,
                        audioService: _audioService,
                      ),
                      const ReportsView(),
                    ],
                  ),
                ),
              ],
            ),
          ),

          // Welcome Overlay
          if (_overlayUser != null && _overlayStatus != null)
            WelcomeOverlay(
              user: _overlayUser!,
              status: _overlayStatus!,
              sessionDuration: _overlayDuration,
              onDismiss: _dismissOverlay,
            ),
        ],
      ),
    );
  }

  Widget _buildBackground() {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF1a1a2e), Color(0xFF16213e), Color(0xFF0f3460)],
        ),
      ),
      child: CustomPaint(painter: _BackgroundPainter(), size: Size.infinite),
    );
  }

  Widget _buildSidebar() {
    return Container(
      width: 80,
      margin: const EdgeInsets.all(16),
      child: GlassContainer(
        padding: const EdgeInsets.symmetric(vertical: 20),
        child: Column(
          children: [
            // Logo
            Container(
              width: 50,
              height: 50,
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [Colors.deepPurple, Colors.indigo],
                ),
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Icon(
                Icons.fingerprint,
                color: Colors.white,
                size: 28,
              ),
            ),

            const SizedBox(height: 40),

            // Dashboard Button
            _buildNavButton(
              icon: Icons.dashboard_rounded,
              index: 0,
              tooltip: 'Dashboard',
            ),

            const SizedBox(height: 16),

            // Registration Button
            _buildNavButton(
              icon: Icons.person_add_rounded,
              index: 1,
              tooltip: 'Ro\'yxatdan o\'tkazish',
            ),

            const SizedBox(height: 16),

            // Reports Button
            _buildNavButton(
              icon: Icons.assessment_rounded,
              index: 2,
              tooltip: 'Hisobotlar',
            ),

            const Spacer(),

            // Connection Status
            Container(
              width: 12,
              height: 12,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: _isReaderConnected ? Colors.green : Colors.red,
                boxShadow: [
                  BoxShadow(
                    color: (_isReaderConnected ? Colors.green : Colors.red)
                        .withValues(alpha: 0.5),
                    blurRadius: 8,
                    spreadRadius: 2,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Text(
              _isReaderConnected ? 'Online' : 'Offline',
              style: GoogleFonts.poppins(fontSize: 10, color: Colors.white54),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildNavButton({
    required IconData icon,
    required int index,
    required String tooltip,
  }) {
    final isSelected = _selectedIndex == index;
    return Tooltip(
      message: tooltip,
      child: GlassButton(
        isSelected: isSelected,
        padding: const EdgeInsets.all(12),
        onPressed: () => _switchToView(index),
        child: Icon(
          icon,
          color: isSelected ? Colors.white : Colors.white54,
          size: 28,
        ),
      ),
    );
  }
}

// ============================================================================
// BACKGROUND PAINTER
// ============================================================================

class _BackgroundPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..style = PaintingStyle.fill;

    // Draw abstract shapes
    paint.color = Colors.deepPurple.withValues(alpha: 0.1);
    canvas.drawCircle(Offset(size.width * 0.1, size.height * 0.2), 200, paint);

    paint.color = Colors.indigo.withValues(alpha: 0.1);
    canvas.drawCircle(Offset(size.width * 0.9, size.height * 0.8), 250, paint);

    paint.color = Colors.purple.withValues(alpha: 0.08);
    canvas.drawCircle(Offset(size.width * 0.5, size.height * 0.1), 150, paint);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

// ============================================================================
// DASHBOARD VIEW
// ============================================================================

class DashboardView extends StatefulWidget {
  final bool isReaderConnected;
  final List<String> readers;
  final String? selectedReader;
  final ValueChanged<String?> onReaderChanged;
  final VoidCallback onDemoScan;

  const DashboardView({
    super.key,
    required this.isReaderConnected,
    required this.readers,
    required this.selectedReader,
    required this.onReaderChanged,
    required this.onDemoScan,
  });

  @override
  State<DashboardView> createState() => _DashboardViewState();
}

class _DashboardViewState extends State<DashboardView> {
  Map<String, int> _stats = {'in': 0, 'out': 0};
  List<AttendanceLog> _recentLogs = [];
  List<Map<String, dynamic>> _currentlyInUsers = []; // Users currently IN
  Timer? _refreshTimer;

  @override
  void initState() {
    super.initState();
    _loadData();
    // Refresh every 5 seconds
    _refreshTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => _loadData(),
    );
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    super.dispose();
  }

  Future<void> _loadData() async {
    final stats = await DatabaseService.getTodayStats();
    final logs = await DatabaseService.getTodayLogs(limit: 20);
    final currentlyIn = await DatabaseService.getCurrentlyInUsers();

    if (mounted) {
      setState(() {
        _stats = stats;
        _recentLogs = logs;
        _currentlyInUsers = currentlyIn;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Dashboard',
                    style: GoogleFonts.poppins(
                      fontSize: 32,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                  Text(
                    DateFormat('EEEE, d MMMM yyyy').format(DateTime.now()),
                    style: GoogleFonts.poppins(
                      fontSize: 14,
                      color: Colors.white54,
                    ),
                  ),
                ],
              ),

              // Reader Selector
              if (widget.readers.length > 1)
                GlassContainer(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                  borderRadius: 12,
                  child: DropdownButton<String>(
                    value: widget.selectedReader,
                    dropdownColor: Colors.deepPurple.shade900,
                    style: GoogleFonts.poppins(color: Colors.white),
                    underline: const SizedBox(),
                    icon: const Icon(
                      Icons.arrow_drop_down,
                      color: Colors.white,
                    ),
                    items: widget.readers.map((reader) {
                      return DropdownMenuItem(
                        value: reader,
                        child: Text(reader),
                      );
                    }).toList(),
                    onChanged: widget.onReaderChanged,
                  ),
                ),
            ],
          ),

          const SizedBox(height: 24),

          // Stats Cards
          Row(
            children: [
              Expanded(
                child: _buildStatCard(
                  'Kirganlar',
                  _stats['in'] ?? 0,
                  Colors.green,
                  Icons.login,
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: _buildStatCard(
                  'Chiqganlar',
                  _stats['out'] ?? 0,
                  Colors.orange,
                  Icons.logout,
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: _buildStatCard(
                  'Hozirda ichkarida',
                  _currentlyInUsers.length,
                  Colors.cyan,
                  Icons.person_pin_circle,
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: _buildStatCard(
                  'Jami harakatlar',
                  (_stats['in'] ?? 0) + (_stats['out'] ?? 0),
                  Colors.blue,
                  Icons.swap_horiz,
                ),
              ),
            ],
          ),

          const SizedBox(height: 24),

          // Main Content - Wrapped in SingleChildScrollView for overflow fix
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                return SingleChildScrollView(
                  child: SizedBox(
                    height: constraints.maxHeight,
                    child: Row(
                      children: [
                        // Left Panel - Currently Working Users
                        Expanded(
                          flex: 2,
                          child: GlassContainer(
                            padding: const EdgeInsets.all(20),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    const Icon(
                                      Icons.work,
                                      color: Colors.cyan,
                                      size: 24,
                                    ),
                                    const SizedBox(width: 12),
                                    Text(
                                      'Hozirda ishlayotganlar',
                                      style: GoogleFonts.poppins(
                                        fontSize: 16,
                                        fontWeight: FontWeight.w600,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ],
                                ),
                                const Divider(
                                  color: Colors.white24,
                                  height: 24,
                                ),
                                Expanded(
                                  child: _currentlyInUsers.isEmpty
                                      ? Center(
                                          child: Column(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Icon(
                                                Icons.person_off,
                                                size: 48,
                                                color: Colors.white24,
                                              ),
                                              const SizedBox(height: 8),
                                              Text(
                                                'Hech kim ishlamayapti',
                                                style: GoogleFonts.poppins(
                                                  color: Colors.white54,
                                                ),
                                              ),
                                            ],
                                          ),
                                        )
                                      : ListView.builder(
                                          itemCount: _currentlyInUsers.length,
                                          itemBuilder: (context, index) {
                                            return _buildCurrentlyInItem(
                                              _currentlyInUsers[index],
                                            );
                                          },
                                        ),
                                ),
                              ],
                            ),
                          ),
                        ),

                        const SizedBox(width: 16),

                        // Center Panel - Status Circle
                        Expanded(
                          flex: 3,
                          child: GlassContainer(
                            padding: const EdgeInsets.all(32),
                            child: SingleChildScrollView(
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [_buildWaitingStatus()],
                              ),
                            ),
                          ),
                        ),

                        const SizedBox(width: 16),

                        // Right Panel - Live Log
                        Expanded(
                          flex: 2,
                          child: GlassContainer(
                            padding: const EdgeInsets.all(20),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    const Icon(
                                      Icons.history,
                                      color: Colors.white,
                                      size: 24,
                                    ),
                                    const SizedBox(width: 12),
                                    Text(
                                      'Jonli Log',
                                      style: GoogleFonts.poppins(
                                        fontSize: 18,
                                        fontWeight: FontWeight.w600,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ],
                                ),
                                const Divider(
                                  color: Colors.white24,
                                  height: 24,
                                ),
                                Expanded(
                                  child: _recentLogs.isEmpty
                                      ? Center(
                                          child: Text(
                                            'Hozircha yozuvlar yo\'q',
                                            style: GoogleFonts.poppins(
                                              color: Colors.white54,
                                            ),
                                          ),
                                        )
                                      : ListView.builder(
                                          itemCount: _recentLogs.length,
                                          itemBuilder: (context, index) {
                                            return _buildLogItem(
                                              _recentLogs[index],
                                            );
                                          },
                                        ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ], // End of Row children (Left, Center, Right panels)
                    ), // End of Row
                  ), // End of SizedBox
                ); // End of SingleChildScrollView return
              }, // End of LayoutBuilder builder function
            ), // End of LayoutBuilder
          ), // End of Expanded (Main Content)
        ], // End of Column children (Header, Stats, Main Content)
      ), // End of Column
    ); // End of Padding
  }

  Widget _buildStatCard(String label, int count, Color color, IconData icon) {
    return GlassContainer(
      padding: const EdgeInsets.all(20),
      child: Row(
        children: [
          Container(
            width: 50,
            height: 50,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.2),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon, color: color, size: 28),
          ),
          const SizedBox(width: 16),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                count.toString(),
                style: GoogleFonts.poppins(
                  fontSize: 28,
                  fontWeight: FontWeight.bold,
                  color: Colors.white,
                ),
              ),
              Text(
                label,
                style: GoogleFonts.poppins(fontSize: 14, color: Colors.white54),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildWaitingStatus() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Connection Status Badge (always visible, non-blocking)
        _buildConnectionStatusBadge(),
        const SizedBox(height: 16),

        // Main NFC Circle - always show, but change color based on status
        PulsingCircle(
          size: 150,
          color: widget.isReaderConnected ? Colors.deepPurple : Colors.grey,
          child: Icon(
            widget.isReaderConnected ? Icons.contactless : Icons.usb_off,
            size: 70,
            color: widget.isReaderConnected ? Colors.white : Colors.white54,
          ),
        ),
        const SizedBox(height: 20),

        // Status Text
        AnimatedStatusText(
          text: widget.isReaderConnected
              ? 'Kartangizni qo\'ying...'
              : 'Reader kutilmoqda...',
          style: GoogleFonts.poppins(
            fontSize: 20,
            fontWeight: FontWeight.w500,
            color: widget.isReaderConnected ? Colors.white : Colors.white54,
          ),
        ),
        const SizedBox(height: 6),

        // Reader name or hint
        Text(
          widget.isReaderConnected && widget.selectedReader != null
              ? widget.selectedReader!
              : 'NFC reader ulang yoki Demo Scan tugmasini bosing',
          style: GoogleFonts.poppins(fontSize: 12, color: Colors.white54),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 16),

        // Demo Scan Button - always available for testing
        ElevatedButton.icon(
          onPressed: widget.onDemoScan,
          icon: const Icon(Icons.bug_report, size: 18),
          label: Text(
            'Demo Scan (Test)',
            style: GoogleFonts.poppins(fontSize: 12),
          ),
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.deepPurple.withValues(alpha: 0.5),
            foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
            ),
          ),
        ),
      ],
    );
  }

  /// Small connection status badge - non-blocking UI element
  Widget _buildConnectionStatusBadge() {
    final isConnected = widget.isReaderConnected;
    final color = isConnected ? Colors.green : Colors.orange;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: color,
              boxShadow: [
                BoxShadow(
                  color: color.withValues(alpha: 0.5),
                  blurRadius: 6,
                  spreadRadius: 1,
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Text(
            isConnected ? '✅ Qurilma ulangan' : '⚠️ Qurilma ulanmagan',
            style: GoogleFonts.poppins(
              fontSize: 13,
              fontWeight: FontWeight.w500,
              color: color,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLogItem(AttendanceLog log) {
    final isIn = log.status == 'IN';
    final color = isIn ? Colors.green : Colors.orange;

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.2),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(
              isIn ? Icons.login : Icons.logout,
              color: color,
              size: 18,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  log.userName ?? 'Noma\'lum',
                  style: GoogleFonts.poppins(
                    color: Colors.white,
                    fontWeight: FontWeight.w500,
                    fontSize: 14,
                  ),
                ),
                Text(
                  '${isIn ? 'Kirdi' : 'Chiqdi'} • ${DateFormat('HH:mm').format(log.timestamp)}',
                  style: GoogleFonts.poppins(
                    color: Colors.white54,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _formatDuration(Duration duration) {
    final hours = duration.inHours;
    final minutes = duration.inMinutes.remainder(60);
    if (hours > 0) {
      return '$hours soat $minutes daqiqa';
    }
    return '$minutes daqiqa';
  }

  Widget _buildCurrentlyInItem(Map<String, dynamic> data) {
    final user = data['user'] as User;
    final sessionDuration = data['sessionDuration'] as Duration;
    // totalTime available for future use: data['totalTime'] as Duration

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.cyan.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.cyan.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: Colors.green.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Icon(Icons.person, color: Colors.green, size: 18),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      user.name,
                      style: GoogleFonts.poppins(
                        color: Colors.white,
                        fontWeight: FontWeight.w500,
                        fontSize: 14,
                      ),
                    ),
                    Text(
                      user.department,
                      style: GoogleFonts.poppins(
                        color: Colors.white54,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          // Working time indicator
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: Colors.green.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.timer, color: Colors.green, size: 14),
                const SizedBox(width: 6),
                Text(
                  'Ishlayotgan: ${_formatDuration(sessionDuration)}',
                  style: GoogleFonts.poppins(
                    color: Colors.green,
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ============================================================================
// REGISTRATION VIEW
// ============================================================================

class RegistrationView extends StatefulWidget {
  final NFCService nfcService;
  final String? selectedReader;
  final AudioService audioService;

  const RegistrationView({
    super.key,
    required this.nfcService,
    required this.selectedReader,
    required this.audioService,
  });

  @override
  State<RegistrationView> createState() => _RegistrationViewState();
}

class _RegistrationViewState extends State<RegistrationView> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _departmentController = TextEditingController();

  String? _scannedCardId;
  bool _isScanning = false;
  bool _isSaving = false;
  List<User> _employees = [];
  bool _isLoadingEmployees = false;
  StreamSubscription<String>? _scanSubscription;

  @override
  void initState() {
    super.initState();
    _loadEmployees();
  }

  Future<void> _loadEmployees() async {
    setState(() {
      _isLoadingEmployees = true;
    });
    try {
      final employees = await DatabaseService.getAllUsers();
      if (mounted) {
        setState(() {
          _employees = employees.where((u) => u.isActive).toList();
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _isLoadingEmployees = false;
        });
      }
    }
  }

  @override
  dispose() {
    _nameController.dispose();
    _departmentController.dispose();
    _scanSubscription?.cancel();
    super.dispose();
  }

  void _startScanning() {
    if (widget.selectedReader == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('NFC Reader topilmadi!'),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    setState(() {
      _isScanning = true;
      _scannedCardId = null;
    });

    _scanSubscription = widget.nfcService
        .pollForCards(widget.selectedReader!)
        .listen((cardId) async {
          _scanSubscription?.cancel();

          // Check if card already exists
          final exists = await DatabaseService.cardExists(cardId);

          if (exists) {
            await widget.audioService.playError();
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    'Bu karta allaqachon ro\'yxatdan o\'tgan: $cardId',
                  ),
                  backgroundColor: Colors.orange,
                ),
              );
              setState(() {
                _isScanning = false;
              });
            }
          } else {
            await widget.audioService.playSuccess();
            if (mounted) {
              setState(() {
                _scannedCardId = cardId;
                _isScanning = false;
              });
            }
          }
        });
  }

  void _cancelScanning() {
    _scanSubscription?.cancel();
    setState(() {
      _isScanning = false;
    });
  }

  Future<void> _saveUser() async {
    if (!_formKey.currentState!.validate()) return;
    if (_scannedCardId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Avval kartani skanerlang!'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }

    setState(() {
      _isSaving = true;
    });

    try {
      final user = User(
        cardId: _scannedCardId!,
        name: _nameController.text.trim(),
        department: _departmentController.text.trim(),
        createdAt: DateTime.now(),
      );

      await DatabaseService.insertUser(user);
      await widget.audioService.playSuccess();

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('${user.name} muvaffaqiyatli ro\'yxatdan o\'tdi!'),
            backgroundColor: Colors.green,
          ),
        );

        // Reset form
        setState(() {
          _scannedCardId = null;
          _nameController.clear();
          _departmentController.clear();
        });
        _loadEmployees();
      }
    } catch (e) {
      await widget.audioService.playError();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Xatolik: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isSaving = false;
        });
      }
    }
  }

  Future<void> _deleteEmployee(User user) async {
    // Show confirmation dialog
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: const Color(0xFF1a1a2e),
        title: Text(
          'Ishchini o\'chirish',
          style: GoogleFonts.poppins(color: Colors.white),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Haqiqatan ham ushbu ishchini o\'chirmoqchimisiz?',
              style: GoogleFonts.poppins(color: Colors.white70),
            ),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    user.name,
                    style: GoogleFonts.poppins(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                    ),
                  ),
                  Text(
                    user.department,
                    style: GoogleFonts.poppins(
                      color: Colors.white54,
                      fontSize: 14,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Text(
              '📝 Eslatma: Tarixi saqlanib qoladi',
              style: GoogleFonts.poppins(color: Colors.green, fontSize: 12),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(
              'Bekor qilish',
              style: GoogleFonts.poppins(color: Colors.white54),
            ),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(context).pop(true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            child: Text('O\'chirish', style: GoogleFonts.poppins()),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      try {
        await DatabaseService.deactivateUser(user.cardId);
        await widget.audioService.playSuccess();

        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('${user.name} o\'chirildi'),
              backgroundColor: Colors.orange,
            ),
          );
          _loadEmployees();
        }
      } catch (e) {
        await widget.audioService.playError();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Xatolik: $e'), backgroundColor: Colors.red),
          );
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header
          Text(
            'Yangi foydalanuvchi',
            style: GoogleFonts.poppins(
              fontSize: 32,
              fontWeight: FontWeight.bold,
              color: Colors.white,
            ),
          ),
          Text(
            'NFC karta bilan ro\'yxatdan o\'tkazish',
            style: GoogleFonts.poppins(fontSize: 14, color: Colors.white54),
          ),

          const SizedBox(height: 32),

          // Registration Form and Employee List
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Left - Card Scan Area
                Expanded(
                  flex: 2,
                  child: GlassContainer(
                    padding: const EdgeInsets.all(32),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (_isScanning)
                          _buildScanningState()
                        else if (_scannedCardId != null)
                          _buildScannedState()
                        else
                          _buildReadyToScan(),
                      ],
                    ),
                  ),
                ),

                const SizedBox(width: 16),

                // Center - Form Fields
                Expanded(
                  flex: 2,
                  child: GlassContainer(
                    padding: const EdgeInsets.all(32),
                    child: Form(
                      key: _formKey,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Ma\'lumotlar',
                            style: GoogleFonts.poppins(
                              fontSize: 20,
                              fontWeight: FontWeight.w600,
                              color: Colors.white,
                            ),
                          ),
                          const SizedBox(height: 24),

                          // Name Field
                          _buildTextField(
                            controller: _nameController,
                            label: 'To\'liq ism',
                            icon: Icons.person,
                            validator: (value) {
                              if (value == null || value.trim().isEmpty) {
                                return 'Ismni kiriting';
                              }
                              return null;
                            },
                          ),

                          const SizedBox(height: 20),

                          // Department Field
                          _buildTextField(
                            controller: _departmentController,
                            label: 'Bo\'lim',
                            icon: Icons.business,
                            validator: (value) {
                              if (value == null || value.trim().isEmpty) {
                                return 'Bo\'limni kiriting';
                              }
                              return null;
                            },
                          ),

                          const Spacer(),

                          // Save Button
                          SizedBox(
                            width: double.infinity,
                            height: 56,
                            child: ElevatedButton(
                              onPressed: _isSaving ? null : _saveUser,
                              style: ElevatedButton.styleFrom(
                                backgroundColor: Colors.deepPurple,
                                foregroundColor: Colors.white,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(16),
                                ),
                              ),
                              child: _isSaving
                                  ? const SizedBox(
                                      width: 24,
                                      height: 24,
                                      child: CircularProgressIndicator(
                                        color: Colors.white,
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : Text(
                                      'Saqlash',
                                      style: GoogleFonts.poppins(
                                        fontSize: 16,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),

                const SizedBox(width: 16),

                // Right - Employee List
                Expanded(
                  flex: 3,
                  child: GlassContainer(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Icon(
                              Icons.people,
                              color: Colors.white,
                              size: 24,
                            ),
                            const SizedBox(width: 12),
                            Text(
                              'Ishchilar ro\'yxati',
                              style: GoogleFonts.poppins(
                                fontSize: 18,
                                fontWeight: FontWeight.w600,
                                color: Colors.white,
                              ),
                            ),
                            const Spacer(),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 6,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.blue.withValues(alpha: 0.2),
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: Text(
                                '${_employees.length} ta',
                                style: GoogleFonts.poppins(
                                  fontSize: 14,
                                  color: Colors.white,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const Divider(color: Colors.white24, height: 24),
                        Expanded(
                          child: _isLoadingEmployees
                              ? const Center(
                                  child: CircularProgressIndicator(
                                    color: Colors.deepPurple,
                                  ),
                                )
                              : _employees.isEmpty
                              ? Center(
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.people_outline,
                                        size: 64,
                                        color: Colors.white.withValues(
                                          alpha: 0.2,
                                        ),
                                      ),
                                      const SizedBox(height: 16),
                                      Text(
                                        'Hozircha ishchilar yo\'q',
                                        style: GoogleFonts.poppins(
                                          color: Colors.white54,
                                        ),
                                      ),
                                    ],
                                  ),
                                )
                              : ListView.builder(
                                  itemCount: _employees.length,
                                  itemBuilder: (context, index) {
                                    return _buildEmployeeItem(
                                      _employees[index],
                                    );
                                  },
                                ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmployeeItem(User user) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: Colors.deepPurple.withValues(alpha: 0.2),
              shape: BoxShape.circle,
            ),
            child: const Icon(Icons.person, color: Colors.deepPurple, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  user.name,
                  style: GoogleFonts.poppins(
                    color: Colors.white,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                Text(
                  user.department,
                  style: GoogleFonts.poppins(
                    color: Colors.white54,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            icon: const Icon(
              Icons.delete_outline,
              color: Colors.redAccent,
              size: 20,
            ),
            onPressed: () => _deleteEmployee(user),
            tooltip: 'O\'chirish',
          ),
        ],
      ),
    );
  }

  Widget _buildTextField({
    required TextEditingController controller,
    required String label,
    required IconData icon,
    String? Function(String?)? validator,
  }) {
    return TextFormField(
      controller: controller,
      validator: validator,
      style: GoogleFonts.poppins(color: Colors.white),
      decoration: InputDecoration(
        labelText: label,
        labelStyle: GoogleFonts.poppins(color: Colors.white54),
        prefixIcon: Icon(icon, color: Colors.white54),
        filled: true,
        fillColor: Colors.white.withValues(alpha: 0.05),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.2)),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.2)),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: Colors.deepPurple, width: 2),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: Colors.red),
        ),
      ),
    );
  }

  Widget _buildReadyToScan() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 150,
          height: 150,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: Colors.white.withValues(alpha: 0.1),
            border: Border.all(color: Colors.white30, width: 2),
          ),
          child: const Icon(Icons.credit_card, size: 60, color: Colors.white54),
        ),
        const SizedBox(height: 24),
        Text(
          'Kartani skanerlang',
          style: GoogleFonts.poppins(fontSize: 18, color: Colors.white),
        ),
        const SizedBox(height: 24),
        ElevatedButton.icon(
          onPressed: _startScanning,
          icon: const Icon(Icons.nfc),
          label: Text('Skanerlashni boshlash', style: GoogleFonts.poppins()),
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.deepPurple,
            foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildScanningState() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        PulsingCircle(
          size: 150,
          color: Colors.blue,
          child: const Icon(Icons.contactless, size: 60, color: Colors.white),
        ),
        const SizedBox(height: 24),
        AnimatedStatusText(
          text: 'Kartangizni qo\'ying...',
          style: GoogleFonts.poppins(fontSize: 18, color: Colors.white),
        ),
        const SizedBox(height: 24),
        TextButton(
          onPressed: _cancelScanning,
          child: Text(
            'Bekor qilish',
            style: GoogleFonts.poppins(color: Colors.white54),
          ),
        ),
      ],
    );
  }

  Widget _buildScannedState() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 150,
          height: 150,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: Colors.green.withValues(alpha: 0.2),
            border: Border.all(color: Colors.green, width: 3),
          ),
          child: const Icon(Icons.check, size: 60, color: Colors.green),
        ),
        const SizedBox(height: 24),
        Text(
          'Karta topildi!',
          style: GoogleFonts.poppins(
            fontSize: 18,
            color: Colors.green,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            _scannedCardId ?? '',
            style: GoogleFonts.robotoMono(fontSize: 16, color: Colors.white),
          ),
        ),
        const SizedBox(height: 24),
        TextButton.icon(
          onPressed: _startScanning,
          icon: const Icon(Icons.refresh, color: Colors.white54),
          label: Text(
            'Boshqa kartani skanerlash',
            style: GoogleFonts.poppins(color: Colors.white54),
          ),
        ),
      ],
    );
  }
}

// ============================================================================
// REPORTS VIEW
// ============================================================================

class ReportsView extends StatefulWidget {
  const ReportsView({super.key});

  @override
  State<ReportsView> createState() => _ReportsViewState();
}

class _ReportsViewState extends State<ReportsView> {
  List<Map<String, dynamic>> _reportData = [];
  List<User> _allUsers = [];
  String? _selectedUserId;
  String _timeRange = 'Bugun';
  DateTime? _customStartDate;
  DateTime? _customEndDate;
  bool _isLoading = false;
  bool _isExporting = false;

  @override
  void initState() {
    super.initState();
    _loadUsers();
    _loadReportData();
  }

  Future<void> _loadUsers() async {
    final users = await DatabaseService.getAllUsers();
    if (mounted) {
      setState(() {
        _allUsers = users;
      });
    }
  }

  Future<void> _loadReportData() async {
    setState(() => _isLoading = true);

    DateTime? startDate;
    DateTime? endDate = DateTime.now();

    final now = DateTime.now();

    switch (_timeRange) {
      case 'Bugun':
        startDate = DateTime(now.year, now.month, now.day);
        break;
      case 'Shu hafta':
        final weekday = now.weekday;
        startDate = now.subtract(Duration(days: weekday - 1));
        startDate = DateTime(startDate.year, startDate.month, startDate.day);
        break;
      case 'Shu oy':
        startDate = DateTime(now.year, now.month, 1);
        break;
      case 'Maxsus sana':
        startDate = _customStartDate;
        endDate = _customEndDate;
        break;
    }

    final data = await DatabaseService.getReportData(
      userId: _selectedUserId,
      startDate: startDate,
      endDate: endDate,
    );

    if (mounted) {
      setState(() {
        _reportData = data;
        _isLoading = false;
      });
    }
  }

  String _formatDuration(Duration? duration) {
    if (duration == null) return '-';
    final hours = duration.inHours;
    final minutes = duration.inMinutes.remainder(60);
    return '${hours}s ${minutes}d';
  }

  Future<void> _exportToExcel() async {
    if (_reportData.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Ma\'lumot yo\'q!'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }

    setState(() => _isExporting = true);

    try {
      final excel = excel_pkg.Excel.createExcel();
      final sheet = excel['Hisobot'];

      // Header row
      sheet.appendRow([
        excel_pkg.TextCellValue('Ism'),
        excel_pkg.TextCellValue('Sana'),
        excel_pkg.TextCellValue('Kirdi vaqti'),
        excel_pkg.TextCellValue('Chiqdi vaqti'),
        excel_pkg.TextCellValue('Jami ishlagan'),
      ]);

      // Style header
      for (int i = 0; i < 5; i++) {
        final cell = sheet.cell(
          excel_pkg.CellIndex.indexByColumnRow(columnIndex: i, rowIndex: 0),
        );
        cell.cellStyle = excel_pkg.CellStyle(
          bold: true,
          backgroundColorHex: excel_pkg.ExcelColor.blue,
          fontColorHex: excel_pkg.ExcelColor.white,
        );
      }

      // Data rows
      for (final row in _reportData) {
        sheet.appendRow([
          excel_pkg.TextCellValue(row['name'] as String),
          excel_pkg.TextCellValue(row['date'] as String),
          excel_pkg.TextCellValue(
            row['first_in'] != null
                ? DateFormat('HH:mm').format(row['first_in'] as DateTime)
                : '-',
          ),
          excel_pkg.TextCellValue(
            row['last_out'] != null
                ? DateFormat('HH:mm').format(row['last_out'] as DateTime)
                : '-',
          ),
          excel_pkg.TextCellValue(
            _formatDuration(row['work_duration'] as Duration?),
          ),
        ]);
      }

      // Auto-fit columns
      for (int i = 0; i < 5; i++) {
        sheet.setColumnWidth(i, 20);
      }

      // Save file
      final String? outputPath = await FilePicker.platform.saveFile(
        dialogTitle: 'Hisobotni saqlash',
        fileName:
            'Hisobot_${DateFormat('yyyy-MM-dd_HHmm').format(DateTime.now())}.xlsx',
        type: FileType.custom,
        allowedExtensions: ['xlsx'],
      );

      if (outputPath != null) {
        final fileBytes = excel.save();
        if (fileBytes != null) {
          final file = File(outputPath);
          await file.writeAsBytes(fileBytes);

          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text('Hisobot saqlandi: $outputPath'),
                backgroundColor: Colors.green,
                duration: const Duration(seconds: 3),
              ),
            );
          }
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Xatolik: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isExporting = false);
      }
    }
  }

  Future<void> _selectCustomDateRange() async {
    final DateTimeRange? picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
      builder: (context, child) {
        return Theme(
          data: ThemeData.dark().copyWith(
            colorScheme: const ColorScheme.dark(
              primary: Colors.deepPurple,
              onPrimary: Colors.white,
              surface: Color(0xFF1a1a2e),
              onSurface: Colors.white,
            ),
          ),
          child: child!,
        );
      },
    );

    if (picked != null) {
      setState(() {
        _customStartDate = picked.start;
        _customEndDate = picked.end;
        _timeRange = 'Maxsus sana';
      });
      _loadReportData();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Hisobotlar',
                    style: GoogleFonts.poppins(
                      fontSize: 32,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                  Text(
                    'Ish vaqti hisoboti va eksport',
                    style: GoogleFonts.poppins(
                      fontSize: 14,
                      color: Colors.white54,
                    ),
                  ),
                ],
              ),
              // Export Button
              ElevatedButton.icon(
                onPressed: _isExporting ? null : _exportToExcel,
                icon: _isExporting
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.download),
                label: Text(
                  'Excelga yuklash',
                  style: GoogleFonts.poppins(fontSize: 14),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.green,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 24,
                    vertical: 16,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
            ],
          ),

          const SizedBox(height: 24),

          // Filters
          GlassContainer(
            padding: const EdgeInsets.all(20),
            child: Row(
              children: [
                // User Filter
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Xodim',
                        style: GoogleFonts.poppins(
                          fontSize: 12,
                          color: Colors.white54,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.2),
                          ),
                        ),
                        child: DropdownButton<String?>(
                          value: _selectedUserId,
                          isExpanded: true,
                          dropdownColor: Colors.deepPurple.shade900,
                          underline: const SizedBox(),
                          style: GoogleFonts.poppins(color: Colors.white),
                          icon: const Icon(
                            Icons.arrow_drop_down,
                            color: Colors.white,
                          ),
                          hint: Text(
                            'Barchasi',
                            style: GoogleFonts.poppins(color: Colors.white54),
                          ),
                          items: [
                            DropdownMenuItem<String?>(
                              value: null,
                              child: Text(
                                'Barchasi',
                                style: GoogleFonts.poppins(),
                              ),
                            ),
                            ..._allUsers.map((user) {
                              return DropdownMenuItem<String?>(
                                value: user.cardId,
                                child: Text(
                                  user.name,
                                  style: GoogleFonts.poppins(),
                                ),
                              );
                            }),
                          ],
                          onChanged: (value) {
                            setState(() => _selectedUserId = value);
                            _loadReportData();
                          },
                        ),
                      ),
                    ],
                  ),
                ),

                const SizedBox(width: 16),

                // Time Range Filter
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Vaqt oralig\'i',
                        style: GoogleFonts.poppins(
                          fontSize: 12,
                          color: Colors.white54,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        children:
                            ['Bugun', 'Shu hafta', 'Shu oy', 'Maxsus sana'].map(
                              (range) {
                                final isSelected = _timeRange == range;
                                return FilterChip(
                                  label: Text(
                                    range,
                                    style: GoogleFonts.poppins(
                                      fontSize: 12,
                                      color: isSelected
                                          ? Colors.white
                                          : Colors.white54,
                                    ),
                                  ),
                                  selected: isSelected,
                                  onSelected: (selected) {
                                    if (range == 'Maxsus sana') {
                                      _selectCustomDateRange();
                                    } else {
                                      setState(() => _timeRange = range);
                                      _loadReportData();
                                    }
                                  },
                                  backgroundColor: Colors.white.withValues(
                                    alpha: 0.05,
                                  ),
                                  selectedColor: Colors.deepPurple.withValues(
                                    alpha: 0.5,
                                  ),
                                  checkmarkColor: Colors.white,
                                  side: BorderSide(
                                    color: isSelected
                                        ? Colors.deepPurple
                                        : Colors.white.withValues(alpha: 0.2),
                                  ),
                                );
                              },
                            ).toList(),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 16),

          // Data Table
          Expanded(
            child: GlassContainer(
              padding: const EdgeInsets.all(20),
              child: _isLoading
                  ? const Center(
                      child: CircularProgressIndicator(
                        color: Colors.deepPurple,
                      ),
                    )
                  : _reportData.isEmpty
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.search_off,
                            size: 64,
                            color: Colors.white.withValues(alpha: 0.2),
                          ),
                          const SizedBox(height: 16),
                          Text(
                            'Ma\'lumot topilmadi',
                            style: GoogleFonts.poppins(
                              fontSize: 18,
                              color: Colors.white54,
                            ),
                          ),
                        ],
                      ),
                    )
                  : SingleChildScrollView(
                      child: Table(
                        border: TableBorder.all(
                          color: Colors.white.withValues(alpha: 0.1),
                        ),
                        defaultVerticalAlignment:
                            TableCellVerticalAlignment.middle,
                        children: [
                          // Header
                          TableRow(
                            decoration: BoxDecoration(
                              color: Colors.deepPurple.withValues(alpha: 0.3),
                            ),
                            children: [
                              _buildTableHeader('Ism'),
                              _buildTableHeader('Sana'),
                              _buildTableHeader('Kirdi vaqti'),
                              _buildTableHeader('Chiqdi vaqti'),
                              _buildTableHeader('Jami ishlagan'),
                            ],
                          ),
                          // Data rows
                          ..._reportData.map((row) {
                            return TableRow(
                              children: [
                                _buildTableCell(row['name'] as String),
                                _buildTableCell(row['date'] as String),
                                _buildTableCell(
                                  row['first_in'] != null
                                      ? DateFormat(
                                          'HH:mm',
                                        ).format(row['first_in'] as DateTime)
                                      : '-',
                                ),
                                _buildTableCell(
                                  row['last_out'] != null
                                      ? DateFormat(
                                          'HH:mm',
                                        ).format(row['last_out'] as DateTime)
                                      : '-',
                                ),
                                _buildTableCell(
                                  _formatDuration(
                                    row['work_duration'] as Duration?,
                                  ),
                                  color: Colors.green,
                                ),
                              ],
                            );
                          }),
                        ],
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTableHeader(String text) {
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Text(
        text,
        style: GoogleFonts.poppins(
          fontSize: 14,
          fontWeight: FontWeight.bold,
          color: Colors.white,
        ),
        textAlign: TextAlign.center,
      ),
    );
  }

  Widget _buildTableCell(String text, {Color? color}) {
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Text(
        text,
        style: GoogleFonts.poppins(
          fontSize: 13,
          color: color ?? Colors.white70,
        ),
        textAlign: TextAlign.center,
      ),
    );
  }
}
