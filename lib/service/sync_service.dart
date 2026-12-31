
import 'package:flutter/foundation.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

import '../database/database_helper.dart';

class SyncService {
  final DatabaseHelper databaseHelper = DatabaseHelper.instance;

  final FirebaseFirestore firestore = FirebaseFirestore.instance;

  final FirebaseAuth auth = FirebaseAuth.instance;

  // Get current Firebase user ID.
  String get currentUserId {
    final user = auth.currentUser;

    if (user == null) {
      throw Exception('No user is currently logged in.');
    }

    return user.uid;
  }

  // Get current user's Firestore collection.
  CollectionReference<Map<String, dynamic>>
      get userTasksCollection {
    return firestore
        .collection('users')
        .doc(currentUserId)
        .collection('tasks');
  }

  // Initialize synchronization table.
  Future<void> initialize() async {
    final db = await databaseHelper.database;

    await db.execute('''
      CREATE TABLE IF NOT EXISTS task_sync (
        localTaskId INTEGER PRIMARY KEY,
        cloudId TEXT NOT NULL,
        userId TEXT,
        pendingUpload INTEGER NOT NULL DEFAULT 0,
        pendingDelete INTEGER NOT NULL DEFAULT 0
      )
    ''');

    final columns = await db.rawQuery(
      'PRAGMA table_info(task_sync)',
    );

    final hasUserId = columns.any(
      (column) => column['name'] == 'userId',
    );

    if (!hasUserId) {
      await db.execute(
        'ALTER TABLE task_sync ADD COLUMN userId TEXT',
      );

      debugPrint('SYNC: Added userId column.');
    }

    // Restore ownership from existing synchronization mappings.
    await db.execute('''
      UPDATE tasks
      SET userId = (
        SELECT task_sync.userId
        FROM task_sync
        WHERE task_sync.localTaskId = tasks.id
      )
      WHERE userId IS NULL
      AND EXISTS (
        SELECT 1
        FROM task_sync
        WHERE task_sync.localTaskId = tasks.id
        AND task_sync.userId IS NOT NULL
      )
    ''');

    debugPrint('SYNC: Database initialized.');
  }

  // Upload one task to Firestore.
  Future<void> syncTask(int localTaskId) async {
    try {
      await initialize();

      final userId = currentUserId;
      final db = await databaseHelper.database;

      debugPrint('========== TASK UPLOAD STARTED ==========');
      debugPrint('Local task ID: $localTaskId');
      debugPrint('User ID: $userId');

      // Retrieve only the current user's task.
      final localTasks = await db.query(
        'tasks',
        where: 'id = ? AND userId = ?',
        whereArgs: [localTaskId, userId],
        limit: 1,
      );

      if (localTasks.isEmpty) {
        debugPrint('SYNC: Local task not found for this user.');
        return;
      }

      final task = localTasks.first;

      debugPrint('Task title: ${task['title']}');

      final mappings = await db.query(
        'task_sync',
        where: 'localTaskId = ?',
        whereArgs: [localTaskId],
        limit: 1,
      );

      DocumentReference<Map<String, dynamic>> cloudDocument;

      if (mappings.isEmpty) {
        cloudDocument = userTasksCollection.doc();

        await db.insert('task_sync', {
          'localTaskId': localTaskId,
          'cloudId': cloudDocument.id,
          'userId': userId,
          'pendingUpload': 1,
          'pendingDelete': 0,
        });

        debugPrint('SYNC: New cloud mapping created.');
      } else {
        final mapping = mappings.first;

        if (mapping['userId'] != userId) {
          throw Exception(
            'Task mapping belongs to another account.',
          );
        }

        if (mapping['pendingDelete'] == 1) {
          throw Exception('Task is waiting for deletion.');
        }

        cloudDocument = userTasksCollection.doc(
          mapping['cloudId'] as String,
        );

        await db.update(
          'task_sync',
          {'pendingUpload': 1},
          where: 'localTaskId = ? AND userId = ?',
          whereArgs: [localTaskId, userId],
        );
      }

      await cloudDocument.set({
        'title': task['title'],
        'completed': task['completed'] == 1,
        'createdAt': task['createdAt'].toString(),
        'updatedAt': FieldValue.serverTimestamp(),
      });

      await db.update(
        'task_sync',
        {'pendingUpload': 0},
        where: 'localTaskId = ? AND userId = ?',
        whereArgs: [localTaskId, userId],
      );

      debugPrint('SUCCESS: Task uploaded!');
      debugPrint('Cloud document ID: ${cloudDocument.id}');
      debugPrint('========== TASK UPLOAD COMPLETED ==========');
    } catch (e, stackTrace) {
      debugPrint('ERROR: Task upload failed!');
      debugPrint('Details: $e');
      debugPrintStack(stackTrace: stackTrace);
      rethrow;
    }
  }

  // Delete a task from Firestore.
  Future<void> deleteTask(int localTaskId) async {
    try {
      await initialize();

      final userId = currentUserId;
      final db = await databaseHelper.database;

      debugPrint('========== TASK DELETE STARTED ==========');

      // Confirm local task ownership.
      final localTasks = await db.query(
        'tasks',
        where: 'id = ? AND userId = ?',
        whereArgs: [localTaskId, userId],
        limit: 1,
      );

      if (localTasks.isEmpty) {
        throw Exception(
          'Task does not belong to the current user.',
        );
      }

      final mappings = await db.query(
        'task_sync',
        where: 'localTaskId = ? AND userId = ?',
        whereArgs: [localTaskId, userId],
        limit: 1,
      );

      if (mappings.isEmpty) {
        debugPrint('SYNC: No cloud mapping. Nothing to delete.');
        return;
      }

      final mapping = mappings.first;

      final cloudId = mapping['cloudId'] as String;

      // Mark deletion as pending.
      await db.update(
        'task_sync',
        {
          'pendingDelete': 1,
          'pendingUpload': 0,
        },
        where: 'localTaskId = ? AND userId = ?',
        whereArgs: [localTaskId, userId],
      );

      // Delete from the current user's Firestore collection.
      await userTasksCollection.doc(cloudId).delete();

      // Remove synchronization mapping.
      await db.delete(
        'task_sync',
        where: 'localTaskId = ? AND userId = ?',
        whereArgs: [localTaskId, userId],
      );

      debugPrint('SUCCESS: Task deleted from Firestore.');
      debugPrint('========== TASK DELETE COMPLETED ==========');
    } catch (e, stackTrace) {
      debugPrint('ERROR: Task deletion failed!');
      debugPrint('Details: $e');
      debugPrintStack(stackTrace: stackTrace);
      rethrow;
    }
  }

  // Synchronize local and cloud tasks.
  Future<void> syncAll() async {
    try {
      await initialize();

      final userId = currentUserId;
      final db = await databaseHelper.database;

      debugPrint('');
      debugPrint('========================================');
      debugPrint('       FIREBASE SYNC STARTED');
      debugPrint('========================================');
      debugPrint('Current user: $userId');

      // 1. Retry pending deletions.
      debugPrint('SYNC: Checking pending deletions...');

      final pendingDeletes = await db.query(
        'task_sync',
        where: 'userId = ? AND pendingDelete = ?',
        whereArgs: [userId, 1],
      );

      for (final mapping in pendingDeletes) {
        final localTaskId = mapping['localTaskId'] as int;
        final cloudId = mapping['cloudId'] as String;

        await userTasksCollection.doc(cloudId).delete();

        // Delete the corresponding local task too.
        await db.delete(
          'tasks',
          where: 'id = ? AND userId = ?',
          whereArgs: [localTaskId, userId],
        );

        await db.delete(
          'task_sync',
          where: 'localTaskId = ? AND userId = ?',
          whereArgs: [localTaskId, userId],
        );

        debugPrint('SYNC: Pending deletion completed.');
      }

      // 2. Retry pending uploads.
      debugPrint('SYNC: Checking pending uploads...');

      final pendingUploads = await db.query(
        'task_sync',
        where: 'userId = ? AND pendingUpload = ? '
            'AND pendingDelete = ?',
        whereArgs: [userId, 1, 0],
      );

      for (final mapping in pendingUploads) {
        final localTaskId = mapping['localTaskId'] as int;

        await syncTask(localTaskId);
      }

      // 3. Download cloud tasks.
      debugPrint('SYNC: Downloading Firestore tasks...');

      final cloudTasks = await userTasksCollection.get();

      debugPrint(
        'Cloud tasks found: ${cloudTasks.docs.length}',
      );

      for (final document in cloudTasks.docs) {
        final cloudTask = document.data();

        final mappings = await db.query(
          'task_sync',
          where: 'cloudId = ? AND userId = ?',
          whereArgs: [document.id, userId],
          limit: 1,
        );

        // New cloud task.
        if (mappings.isEmpty) {
          final localTaskId = await db.insert('tasks', {
            'userId': userId,
            'title': cloudTask['title'] ?? '',
            'completed':
                cloudTask['completed'] == true ? 1 : 0,
            'createdAt': _dateString(cloudTask['createdAt']),
          });

          await db.insert('task_sync', {
            'localTaskId': localTaskId,
            'cloudId': document.id,
            'userId': userId,
            'pendingUpload': 0,
            'pendingDelete': 0,
          });

          debugPrint('DOWNLOADED: ${cloudTask['title']}');

          continue;
        }

        final mapping = mappings.first;

        if (mapping['pendingUpload'] == 1 ||
            mapping['pendingDelete'] == 1) {
          debugPrint(
            'SYNC: Skipped pending task ${document.id}',
          );

          continue;
        }

        // Update existing task belonging to this user.
        await db.update(
          'tasks',
          {
            'title': cloudTask['title'] ?? '',
            'completed':
                cloudTask['completed'] == true ? 1 : 0,
            'createdAt': _dateString(cloudTask['createdAt']),
          },
          where: 'id = ? AND userId = ?',
          whereArgs: [
            mapping['localTaskId'],
            userId,
          ],
        );

        debugPrint(
          'UPDATED LOCAL TASK: ${cloudTask['title']}',
        );
      }

      debugPrint('');
      debugPrint('========================================');
      debugPrint('       FIREBASE SYNC COMPLETED');
      debugPrint('========================================');
      debugPrint('');
    } catch (e, stackTrace) {
      debugPrint('');
      debugPrint('========== FIREBASE SYNC ERROR ==========');
      debugPrint('Details: $e');
      debugPrintStack(stackTrace: stackTrace);
      debugPrint('========================================');

      rethrow;
    }
  }

  // Convert Firestore date or text date into a string.
  String _dateString(dynamic value) {
    if (value is Timestamp) {
      return value.toDate().toIso8601String();
    }

    return value?.toString() ??
        DateTime.now().toIso8601String();
  }
}
