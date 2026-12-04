import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

/// Originální strana zadání (s obrázky) – dá se přibližovat a listovat.
class PdfPagePanel extends StatelessWidget {
  final String path;
  final int page;
  final String title;
  const PdfPagePanel(
      {super.key, required this.path, required this.page, this.title = 'Obrázky z testu'});

  @override
  Widget build(BuildContext context) {
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        ListTile(
          dense: true,
          leading: const Icon(Icons.image_outlined),
          title: Text('$title (strana $page)'),
          subtitle: const Text('Přibliž dvěma prsty / Ctrl + kolečko, listuj posunem.'),
          trailing: IconButton(
            tooltip: 'Celá obrazovka',
            icon: const Icon(Icons.fullscreen),
            onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                    builder: (_) => PdfFullScreen(path: path, page: page, title: title))),
          ),
        ),
        SizedBox(
          height: 460,
          child: PdfViewer.file(path, key: ValueKey('$path#$page'), initialPageNumber: page),
        ),
      ]),
    );
  }
}

class PdfFullScreen extends StatelessWidget {
  final String path;
  final int page;
  final String title;
  const PdfFullScreen({super.key, required this.path, this.page = 1, this.title = 'Zadání'});

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(title)),
        body: PdfViewer.file(path, initialPageNumber: page),
      );
}
