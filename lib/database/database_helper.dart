
import 'package:sqflite/sqflite.dart';
import 'package:path/path.dart';

class DatabaseHelper {
  static final DatabaseHelper instance = DatabaseHelper._init();

  static Database? _database;

  DatabaseHelper._init();

  // Open database.
  Future<Database> get database async {
    if (_database != null) {
      return _database!;
    }

    _database = await _initDatabase();

    return _database!;
  }

  // Initialize database.
  Future<Database> _initDatabase() async {
    final databasePath = await getDatabasesPath();

    final path = join(databasePath, 'todo_database.db');

    return await openDatabase(
      path,
      version: 2,
      onCreate: _createDatabase,
      onUpgrade: _onUpgrade,
    );
  }

  // Create tasks table.
  Future<void> _createDatabase(
    Database db,
    int version,
  ) async {
    await db.execute('''
      CREATE TABLE tasks (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        userId TEXT NOT NULL,
        title TEXT NOT NULL,
        completed INTEGER NOT NULL DEFAULT 0,
        createdAt TEXT NOT NULL
      )
    ''');
  }

  // Upgrade existing database without deleting tasks.
  Future<void> _onUpgrade(
    Database db,
    int oldVersion,
    int newVersion,
  ) async {
    if (oldVersion < 2) {
      await db.execute(
        'ALTER TABLE tasks ADD COLUMN userId TEXT',
      );
    }
  }

  // Insert a new task for the logged-in user.
  Future<int> insertTask(
    String title,
    String userId,
  ) async {
    final db = await database;

    return await db.insert(
      'tasks',
      {
        'userId': userId,
        'title': title,
        'completed': 0,
        'createdAt': DateTime.now().toIso8601String(),
      },
    );
  }

  // Get only the logged-in user's tasks.
  Future<List<Map<String, dynamic>>> getTasks(
    String userId,
  ) async {
    final db = await database;

    return await db.query(
      'tasks',
      where: 'userId = ?',
      whereArgs: [userId],
      orderBy: 'id DESC',
    );
  }

  // Update only the logged-in user's task.
  Future<int> updateTask(
    int id,
    String userId,
    Map<String, dynamic> task,
  ) async {
    final db = await database;

    return await db.update(
      'tasks',
      task,
      where: 'id = ? AND userId = ?',
      whereArgs: [id, userId],
    );
  }

  // Delete only the logged-in user's task.
  Future<int> deleteTask(
    int id,
    String userId,
  ) async {
    final db = await database;

    return await db.delete(
      'tasks',
      where: 'id = ? AND userId = ?',
      whereArgs: [id, userId],
    );
  }
}
