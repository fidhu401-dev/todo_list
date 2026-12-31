
import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import '../database/database_helper.dart';
import '../screens/auth_service.dart';
import '../service/sync_service.dart';

class TodoListPage extends StatefulWidget {
  const TodoListPage({super.key});

  @override
  State<TodoListPage> createState() => _TodoListPageState();
}

class _TodoListPageState extends State<TodoListPage> {
  final DatabaseHelper databaseHelper = DatabaseHelper.instance;
  final AuthService authService = AuthService();
  final SyncService syncService = SyncService();

  List<Map<String, dynamic>> tasks = [];

  String selectedFilter = 'Today';
  DateTime selectedDate = DateUtils.dateOnly(DateTime.now());
  bool isLoading = true;
  bool isDeleting = false;

  String? get currentUserId {
    return FirebaseAuth.instance.currentUser?.uid;
  }

  @override
  void initState() {
    super.initState();
    initializeAppData();
  }

  // Load local tasks and synchronize with Firestore.
  Future<void> initializeAppData() async {
    await loadTasks();
    
    try {
      await syncService.syncAll();
    } catch (e) {
      debugPrint('Initial sync error: $e');
    }

    await loadTasks();
  }

  // Synchronize a task safely.
  Future<void> syncTaskSafely(int taskId) async {
    try {
      await syncService.syncTask(taskId);
    } catch (e) {
      debugPrint('Task sync error: $e');
    }
  }

  // Load only the logged-in user's tasks.
  Future<void> loadTasks() async {
    final userId = currentUserId;

    if (userId == null) return;

    try {
      final data = await databaseHelper.getTasks(userId);

      if (!mounted) return;

      setState(() {
        tasks = data;
        isLoading = false;
      });
    } catch (e) {
      debugPrint('Load tasks error: $e');

      if (mounted) {
        setState(() {
          isLoading = false;
        });
      }
    }
  }

  // Logout confirmation.
  Future<void> confirmLogout() async {
    final bool? shouldLogout = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('Logout'),
          content: const Text(
            'Are you sure you want to logout?',
          ),
          actions: [
            TextButton(
              onPressed: () {
                Navigator.pop(dialogContext, false);
              },
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () {
                Navigator.pop(dialogContext, true);
              },
              child: const Text('Logout'),
            ),
          ],
        );
      },
    );

    if (shouldLogout == true) {
      await authService.signOut();
    }
  }

  // Yesterday's date.
  DateTime get yesterday {
    return DateUtils.dateOnly(
      DateTime.now().subtract(const Duration(days: 1)),
    );
  }

  // Select custom date.
  Future<void> selectCustomDate() async {
    final DateTime? pickedDate = await showDatePicker(
      context: context,
      initialDate: selectedDate,
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
    );

    if (pickedDate == null) return;

    setState(() {
      selectedFilter = 'Custom Date';
      selectedDate = DateUtils.dateOnly(pickedDate);
    });
  }

  // Filter tasks based on selected date.
  List<Map<String, dynamic>> get filteredTasks {
    DateTime filterDate;

    if (selectedFilter == 'Today') {
      filterDate = DateUtils.dateOnly(DateTime.now());
    } else if (selectedFilter == 'Yesterday') {
      filterDate = yesterday;
    } else {
      filterDate = selectedDate;
    }

    return tasks.where((task) {
      final createdAt = task['createdAt'];

      if (createdAt == null) return false;

      try {
        final DateTime taskDate;

        if (createdAt is DateTime) {
          taskDate = createdAt;
        } else {
          taskDate = DateTime.parse(createdAt.toString());
        }

        return DateUtils.isSameDay(taskDate, filterDate);
      } catch (e) {
        debugPrint('Invalid task date: $e');
        return false;
      }
    }).toList();
  }

  // Add or edit a task.
  Future<void> showTaskDialog({
    Map<String, dynamic>? task,
  }) async {
    final userId = currentUserId;

    if (userId == null) return;

    final selectedTask = task;

    final String? title = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        return TaskDialog(
          initialTitle: selectedTask == null
              ? ''
              : selectedTask['title'].toString(),
          isEditing: selectedTask != null,
        );
      },
    );

    if (!mounted || title == null || title.trim().isEmpty) {
      return;
    }

    try {
      if (selectedTask == null) {
        final taskId = await databaseHelper.insertTask(
          title.trim(),
          userId,
        );

        await syncTaskSafely(taskId);
      } else {
        final taskId = selectedTask['id'] as int;

        await databaseHelper.updateTask(
          taskId,
          userId,
          {'title': title.trim()},
        );

        await syncTaskSafely(taskId);
      }

      await loadTasks();
    } catch (e) {
      debugPrint('Save task error: $e');
    }
  }

  // Delete task from Firestore and SQLite.
  Future<void> deleteTask(int index) async {
    if (isDeleting) return;

    final userId = currentUserId;

    if (userId == null) {
      debugPrint('DELETE ERROR: No logged-in user.');
      return;
    }

    final visibleTasks = filteredTasks;

    if (index < 0 || index >= visibleTasks.length) {
      return;
    }

    final task = visibleTasks[index];
    final taskId = task['id'] as int;

    // Ask for confirmation.
    final bool? confirm = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('Delete Task'),
          content: Text(
            'Are you sure you want to delete "${task['title']}"?',
          ),
          actions: [
            TextButton(
              onPressed: () {
                Navigator.pop(dialogContext, false);
              },
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.red,
                foregroundColor: Colors.white,
              ),
              onPressed: () {
                Navigator.pop(dialogContext, true);
              },
              child: const Text('Delete'),
            ),
          ],
        );
      },
    );

    if (confirm != true) return;

    setState(() {
      isDeleting = true;
    });

    try {
      debugPrint('========== DELETE STARTED ==========');
      debugPrint('Task ID: $taskId');
      debugPrint('User ID: $userId');

      // STEP 1:
      // Delete the cloud task first.
      // The task must still exist locally so SyncService
      // can find its Firestore mapping.
      await syncService.deleteTask(taskId);

      // STEP 2:
      // Delete the task from SQLite.
      final deletedRows = await databaseHelper.deleteTask(
        taskId,
        userId,
      );

      debugPrint('SQLite deleted rows: $deletedRows');

      if (deletedRows > 0) {
        debugPrint('SUCCESS: Task deleted from SQLite.');
      } else {
        debugPrint('WARNING: No matching local task found.');
      }

      debugPrint('========== DELETE COMPLETED ==========');

      await loadTasks();

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Task deleted successfully.'),
          ),
        );
      }
    } catch (e, stackTrace) {
      debugPrint('========== DELETE ERROR ==========');
      debugPrint('Error: $e');
      debugPrintStack(stackTrace: stackTrace);

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Could not delete task: $e'),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          isDeleting = false;
        });
      }
    }
  }

  // Complete or uncomplete task.
  Future<void> toggleTask(int index, bool? value) async {
    final userId = currentUserId;

    if (userId == null) return;

    final task = filteredTasks[index];
    final taskId = task['id'] as int;

    try {
      await databaseHelper.updateTask(
        taskId,
        userId,
        {'completed': value == true ? 1 : 0},
      );

      await syncTaskSafely(taskId);

      await loadTasks();
    } catch (e) {
      debugPrint('Update task error: $e');
    }
  }

  // Format selected date.
  String get formattedDate {
    final date = selectedFilter == 'Today'
        ? DateTime.now()
        : selectedFilter == 'Yesterday'
            ? yesterday
            : selectedDate;

    const months = [
      'January',
      'February',
      'March',
      'April',
      'May',
      'June',
      'July',
      'August',
      'September',
      'October',
      'November',
      'December',
    ];

    return '${date.day} ${months[date.month - 1]} ${date.year}';
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final visibleTasks = filteredTasks;

    final completedCount = visibleTasks.where((task) {
      return task['completed'] == 1 ||
          task['completed'] == true;
    }).length;

    final totalCount = visibleTasks.length;

    final progress = totalCount == 0
        ? 0.0
        : completedCount / totalCount;

    final userName =
        FirebaseAuth.instance.currentUser?.displayName?.trim();

    final greetingName =
        userName != null && userName.isNotEmpty
            ? userName.split(' ').first
            : 'there';

    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'My Tasks',
          style: TextStyle(
            fontWeight: FontWeight.bold,
            fontSize: 21,
          ),
        ),
        actions: [
          IconButton(
            tooltip: 'Logout',
            onPressed: confirmLogout,
            icon: const Icon(Icons.logout_rounded),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Welcome Section
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Hello, $greetingName 👋',
                    style: TextStyle(
                      fontSize: 25,
                      fontWeight: FontWeight.bold,
                      color: colors.onSurface,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Let\'s make today productive!',
                    style: TextStyle(
                      fontSize: 14,
                      color: colors.onSurface.withValues(alpha: 0.6),
                    ),
                  ),
                ],
              ),
            ),

            // Progress Card
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: [
                      Color(0xFF8F304B),
                      Color(0xFF542033),
                    ],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                  borderRadius: BorderRadius.circular(22),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment:
                          MainAxisAlignment.spaceBetween,
                      children: [
                        const Text(
                          'Your Progress',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 17,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 7,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Text(
                            '$completedCount / $totalCount completed',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 18),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: LinearProgressIndicator(
                        value: progress,
                        minHeight: 9,
                        backgroundColor:
                            Colors.white.withValues(alpha: 0.2),
                        valueColor:
                            const AlwaysStoppedAnimation<Color>(
                          Colors.white,
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      totalCount == 0
                          ? 'No tasks yet. Start by adding one!'
                          : '$completedCount of $totalCount tasks completed. Keep going!',
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.85),
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
            ),

            const SizedBox(height: 28),

            // My Schedule Heading
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'My Schedule',
                    style: TextStyle(
                      fontSize: 19,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  Row(
                    children: [
                      Icon(
                        Icons.calendar_month_outlined,
                        size: 17,
                        color: colors.secondary,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        formattedDate,
                        style: TextStyle(
                          fontSize: 12,
                          color: colors.onSurface.withValues(alpha: 0.65),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),

            const SizedBox(height: 14),

            // Date Filters
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(
                children: [
                  buildFilterChip('Today'),
                  const SizedBox(width: 10),
                  buildFilterChip('Yesterday'),
                  const SizedBox(width: 10),
                  buildFilterChip('Custom Date'),
                ],
              ),
            ),

            const SizedBox(height: 20),

            // Task List Heading
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'Tasks',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  Text(
                    '$totalCount tasks',
                    style: TextStyle(
                      fontSize: 12,
                      color: colors.onSurface.withValues(alpha: 0.6),
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 12),

            // Task List
            Expanded(
              child: isLoading
                  ? const Center(
                      child: CircularProgressIndicator(),
                    )
                  : visibleTasks.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(25),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.task_alt_rounded,
                                  size: 65,
                                  color: colors.secondary.withValues(
                                    alpha: 0.7,
                                  ),
                                ),
                                const SizedBox(height: 15),
                                const Text(
                                  'No tasks for this date!',
                                  style: TextStyle(
                                    fontSize: 18,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                const SizedBox(height: 7),
                                Text(
                                  selectedFilter == 'Today'
                                      ? 'Tap the + button to add your first task.'
                                      : 'There are no tasks recorded for this date.',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: colors.onSurface.withValues(
                                      alpha: 0.6,
                                    ),
                                    fontSize: 13,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.only(
                            left: 15,
                            right: 15,
                            bottom: 90,
                          ),
                          itemCount: visibleTasks.length,
                          itemBuilder: (context, index) {
                            final task = visibleTasks[index];

                            final bool isCompleted =
                                task['completed'] == 1 ||
                                task['completed'] == true;

                            return Container(
                              margin: const EdgeInsets.only(bottom: 12),
                              decoration: BoxDecoration(
                                color: colors.surface,
                                borderRadius: BorderRadius.circular(17),
                                border: Border.all(
                                  color: isCompleted
                                      ? colors.primary.withValues(
                                          alpha: 0.3,
                                        )
                                      : colors.outline.withValues(
                                          alpha: 0.15,
                                        ),
                                ),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 8,
                                ),
                                child: Row(
                                  children: [
                                    Checkbox(
                                      value: isCompleted,
                                      onChanged: (value) {
                                        toggleTask(index, value);
                                      },
                                    ),
                                    const SizedBox(width: 5),
                                    Expanded(
                                      child: Text(
                                        task['title'].toString(),
                                        style: TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w500,
                                          decoration: isCompleted
                                              ? TextDecoration.lineThrough
                                              : TextDecoration.none,
                                          color: isCompleted
                                              ? colors.onSurface.withValues(
                                                  alpha: 0.4,
                                                )
                                              : colors.onSurface,
                                        ),
                                      ),
                                    ),
                                    IconButton(
                                      tooltip: 'Edit task',
                                      icon: Icon(
                                        Icons.edit_outlined,
                                        color: colors.secondary,
                                        size: 20,
                                      ),
                                      onPressed: () {
                                        showTaskDialog(task: task);
                                      },
                                    ),
                                    IconButton(
                                      tooltip: 'Delete task',
                                      icon: const Icon(
                                        Icons.delete_outline_rounded,
                                        color: Color(0xFFE57373),
                                        size: 21,
                                      ),
                                      onPressed: isDeleting
                                          ? null
                                          : () {
                                              deleteTask(index);
                                            },
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
            ),
          ],
        ),
      ),

      // Add Task Button
      floatingActionButton: selectedFilter == 'Today'
          ? FloatingActionButton.extended(
              onPressed: () {
                showTaskDialog();
              },
              icon: const Icon(Icons.add),
              label: const Text(
                'Add Task',
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                ),
              ),
            )
          : null,
    );
  }

  // Date filter chips.
  Widget buildFilterChip(String filter) {
    final colors = Theme.of(context).colorScheme;
    final isSelected = selectedFilter == filter;

    return ChoiceChip(
      label: Text(filter),
      selected: isSelected,
      showCheckmark: false,
      selectedColor: colors.primary,
      backgroundColor: colors.surface,
      side: BorderSide(
        color: isSelected
            ? colors.primary
            : colors.outline.withValues(alpha: 0.25),
      ),
      labelStyle: TextStyle(
        color: isSelected ? Colors.white : colors.onSurface,
        fontWeight: FontWeight.w600,
        fontSize: 12,
      ),
      padding: const EdgeInsets.symmetric(
        horizontal: 10,
        vertical: 8,
      ),
      onSelected: (value) {
        if (filter == 'Custom Date') {
          selectCustomDate();
        } else {
          setState(() {
            selectedFilter = filter;

            if (filter == 'Today') {
              selectedDate = DateUtils.dateOnly(DateTime.now());
            } else {
              selectedDate = yesterday;
            }
          });
        }
      },
    );
  }
}

// Add / Edit Task Dialog

class TaskDialog extends StatefulWidget {
  final String initialTitle;
  final bool isEditing;

  const TaskDialog({
    super.key,
    required this.initialTitle,
    required this.isEditing,
  });

  @override
  State<TaskDialog> createState() => _TaskDialogState();
}

class _TaskDialogState extends State<TaskDialog> {
  late TextEditingController controller;

  @override
  void initState() {
    super.initState();

    controller = TextEditingController(
      text: widget.initialTitle,
    );
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(
        widget.isEditing ? 'Edit Task' : 'Add Task',
        style: const TextStyle(
          fontWeight: FontWeight.bold,
        ),
      ),
      content: TextField(
        controller: controller,
        autofocus: true,
        decoration: const InputDecoration(
          hintText: 'Enter your task',
          prefixIcon: Icon(Icons.task_alt),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () {
            Navigator.pop(context);
          },
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: () {
            final title = controller.text.trim();

            if (title.isEmpty) return;

            Navigator.pop(context, title);
          },
          child: Text(
            widget.isEditing ? 'Update' : 'Add',
          ),
        ),
      ],
    );
  }
}
