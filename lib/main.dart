import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'src/ui/home_page.dart';
import 'src/ui/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();
  runApp(ImageTilesApp(prefs: prefs));
}

class ImageTilesApp extends StatelessWidget {
  const ImageTilesApp({super.key, required this.prefs});

  final SharedPreferences prefs;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Image Tiles',
    debugShowCheckedModeBanner: false,
    theme: buildTheme(),
    home: HomePage(prefs: prefs),
  );
}
