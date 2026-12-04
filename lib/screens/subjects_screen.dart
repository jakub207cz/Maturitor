import 'package:material_ui/material_ui.dart';

import '../common.dart';
import 'subject_detail_screen.dart';

class SubjectsScreen extends StatelessWidget {
  const SubjectsScreen({super.key});

  Future<void> _add(BuildContext context) async {
    final c = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Nový předmět'),
        content: TextField(
          controller: c,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Název předmětu'),
          onSubmitted: (v) => Navigator.pop(context, v),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Zrušit')),
          FilledButton(
              onPressed: () => Navigator.pop(context, c.text),
              child: const Text('Přidat')),
        ],
      ),
    );
    if (name != null && name.trim().isNotEmpty) store.addSubject(name.trim());
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Předměty')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _add(context),
        icon: const Icon(Icons.add),
        label: const Text('Předmět'),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 96),
        children: [
          for (final s in store.subjects)
            Card(
              child: ListTile(
                leading: CircleAvatar(
                  backgroundColor: Color(s.colorValue),
                  child: Text(s.name[0],
                      style: const TextStyle(color: Colors.white)),
                ),
                title: Text(s.name),
                subtitle: Text(
                    '${s.sources.length} zdrojů · ${s.topics.length} témat · '
                    'obtížnost ${s.difficulty.toStringAsFixed(1)}'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                      builder: (_) => SubjectDetailScreen(subject: s)),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
