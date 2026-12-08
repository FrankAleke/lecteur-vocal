import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() => runApp(const App());

class App extends StatelessWidget {
  const App({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Lecteur Vocal',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark(useMaterial3: true).copyWith(
        colorScheme: const ColorScheme.dark(primary: Color(0xFF2EC4A6)),
      ),
      home: const Home(),
    );
  }
}

class Home extends StatefulWidget {
  const Home({super.key});

  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  final tts = FlutterTts();
  final player = AudioPlayer();
  final ctrl = TextEditingController();
  late SharedPreferences prefs;

  static const langs = {
    'Français': 'fr-FR',
    'English': 'en-US',
    'Español': 'es-ES',
    'Português': 'pt-PT',
    'Deutsch': 'de-DE',
  };

  // Voix naturelles Google Cloud TTS (féminine, masculine)
  static const gVoices = {
    'fr-FR': ['fr-FR-Neural2-A', 'fr-FR-Neural2-B'],
    'en-US': ['en-US-Neural2-F', 'en-US-Neural2-D'],
    'es-ES': ['es-ES-Neural2-A', 'es-ES-Neural2-B'],
    'pt-PT': ['pt-PT-Standard-A', 'pt-PT-Standard-B'],
    'de-DE': ['de-DE-Neural2-F', 'de-DE-Neural2-B'],
  };

  bool natural = false;
  String lang = 'fr-FR';
  String? phoneVoice;
  String gVoice = 'fr-FR-Neural2-A';
  double rate = 0.5;
  double pitch = 1.0;
  double size = 16;
  String apiKey = '';
  bool busy = false;
  bool playing = false;
  List<Map<String, String>> voices = [];
  List<String> library = [];

  @override
  void initState() {
    super.initState();
    init();
  }

  Future<void> init() async {
    prefs = await SharedPreferences.getInstance();
    apiKey = prefs.getString('key') ?? '';
    library = prefs.getStringList('lib') ?? [];
    tts.setCompletionHandler(() {
      if (mounted) setState(() => playing = false);
    });
    player.onPlayerComplete.listen((_) {
      if (mounted) setState(() => playing = false);
    });
    await loadVoices();
    if (mounted) setState(() {});
  }

  Future<void> loadVoices() async {
    final raw = (await tts.getVoices) as List? ?? [];
    final prefix = lang.substring(0, 2);
    voices = raw
        .where((e) => (e['locale'] ?? '')
            .toString()
            .replaceAll('_', '-')
            .startsWith(prefix))
        .map<Map<String, String>>((e) => {
              'name': e['name'].toString(),
              'locale': e['locale'].toString(),
            })
        .toList();
    voices.sort((a, b) => a['name']!.compareTo(b['name']!));
    phoneVoice = null;
  }

  void msg(String t) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t)));
  }

  List<String> chunks(String t) {
    final res = <String>[];
    var cur = '';
    for (final s in t.split(RegExp(r'(?<=[.!?\n])'))) {
      if ((cur + s).length > 1500 && cur.isNotEmpty) {
        res.add(cur);
        cur = '';
      }
      cur += s;
    }
    if (cur.trim().isNotEmpty) res.add(cur);
    return res;
  }

  Future<List<int>?> fetchNatural(String text) async {
    if (apiKey.isEmpty) {
      msg('Ajoute ta clé API dans les paramètres (engrenage).');
      return null;
    }
    setState(() => busy = true);
    try {
      final out = <int>[];
      for (final part in chunks(text)) {
        final r = await http.post(
          Uri.parse(
              'https://texttospeech.googleapis.com/v1/text:synthesize?key=$apiKey'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'input': {'text': part},
            'voice': {
              'languageCode': lang,
              if (gVoice.isNotEmpty) 'name': gVoice,
            },
            'audioConfig': {
              'audioEncoding': 'MP3',
              'speakingRate': rate * 2,
            },
          }),
        );
        if (r.statusCode != 200) {
          msg('Erreur API (${r.statusCode}). Vérifie ta clé.');
          return null;
        }
        out.addAll(base64Decode(jsonDecode(r.body)['audioContent']));
      }
      return out;
    } catch (e) {
      msg('Erreur : vérifie ta connexion internet.');
      return null;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> preparePhone() async {
    await tts.setLanguage(lang);
    await tts.setSpeechRate(rate);
    await tts.setPitch(pitch);
    if (phoneVoice != null) {
      final v = voices.firstWhere((e) => e['name'] == phoneVoice);
      await tts.setVoice(v);
    }
  }

  Future<void> speak() async {
    final t = ctrl.text.trim();
    if (t.isEmpty) return;
    setState(() => playing = true);
    if (natural) {
      final bytes = await fetchNatural(t);
      if (bytes == null) {
        setState(() => playing = false);
        return;
      }
      await player.play(BytesSource(Uint8List.fromList(bytes)));
    } else {
      await preparePhone();
      await tts.speak(t);
    }
  }

  Future<void> stop() async {
    await tts.stop();
    await player.stop();
    setState(() => playing = false);
  }

  Future<void> download() async {
    final t = ctrl.text.trim();
    if (t.isEmpty) return;
    final dir = await getExternalStorageDirectory() ??
        await getApplicationDocumentsDirectory();
    final stamp = DateTime.now().millisecondsSinceEpoch;
    String path;
    if (natural) {
      final bytes = await fetchNatural(t);
      if (bytes == null) return;
      path = '${dir.path}/audio_$stamp.mp3';
      await File(path).writeAsBytes(bytes);
    } else {
      setState(() => busy = true);
      await preparePhone();
      path = '${dir.path}/audio_$stamp.wav';
      await tts.awaitSynthCompletion(true);
      await tts.synthesizeToFile(t, path, true);
      setState(() => busy = false);
    }
    if (!File(path).existsSync()) {
      msg("L'export a échoué avec cette voix.");
      return;
    }
    await Share.shareXFiles([XFile(path)], text: 'Audio généré');
  }

  Future<void> importFile() async {
    final r = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['txt', 'md'],
      withData: true,
    );
    final bytes = r?.files.single.bytes;
    if (bytes != null) {
      setState(() => ctrl.text = utf8.decode(bytes, allowMalformed: true));
    }
  }

  Future<void> saveText() async {
    final t = ctrl.text.trim();
    if (t.isEmpty) return;
    library.insert(0, t);
    await prefs.setStringList('lib', library);
    msg('Enregistré dans la bibliothèque');
  }

  void openLibrary() {
    showModalBottomSheet(
      context: context,
      builder: (_) => StatefulBuilder(
        builder: (c, set) => library.isEmpty
            ? const Padding(
                padding: EdgeInsets.all(24),
                child: Text('Bibliothèque vide.'),
              )
            : ListView(
                children: [
                  for (var i = 0; i < library.length; i++)
                    ListTile(
                      title: Text(library[i],
                          maxLines: 2, overflow: TextOverflow.ellipsis),
                      onTap: () {
                        setState(() => ctrl.text = library[i]);
                        Navigator.pop(c);
                      },
                      trailing: IconButton(
                        icon: const Icon(Icons.delete_outline),
                        onPressed: () async {
                          library.removeAt(i);
                          await prefs.setStringList('lib', library);
                          set(() {});
                        },
                      ),
                    ),
                ],
              ),
      ),
    );
  }

  void openSettings() {
    final kc = TextEditingController(text: apiKey);
    showDialog(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Voix naturelle'),
        content: TextField(
          controller: kc,
          obscureText: true,
          decoration: const InputDecoration(
            labelText: 'Clé API Google Cloud Text-to-Speech',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              apiKey = kc.text.trim();
              await prefs.setString('key', apiKey);
              if (c.mounted) Navigator.pop(c);
            },
            child: const Text('Enregistrer'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final natList = gVoices[lang] ?? <String>[];
    return Scaffold(
      appBar: AppBar(
        title: const Text('Lecteur Vocal'),
        actions: [
          IconButton(
              icon: const Icon(Icons.library_books_outlined),
              onPressed: openLibrary),
          IconButton(
              icon: const Icon(Icons.settings_outlined),
              onPressed: openSettings),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: false, label: Text('Voix du téléphone')),
              ButtonSegment(value: true, label: Text('Voix naturelle')),
            ],
            selected: {natural},
            onSelectionChanged: (s) => setState(() => natural = s.first),
          ),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(
              child: DropdownButton<String>(
                isExpanded: true,
                value: lang,
                items: [
                  for (final e in langs.entries)
                    DropdownMenuItem(value: e.value, child: Text(e.key)),
                ],
                onChanged: (v) async {
                  lang = v!;
                  gVoice = (gVoices[lang] ?? [''])[0];
                  await loadVoices();
                  setState(() {});
                },
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: natural
                  ? DropdownButton<String>(
                      isExpanded: true,
                      value: natList.contains(gVoice) ? gVoice : null,
                      hint: const Text('Voix'),
                      items: [
                        for (var i = 0; i < natList.length; i++)
                          DropdownMenuItem(
                              value: natList[i],
                              child: Text(i == 0 ? 'Femme' : 'Homme')),
                      ],
                      onChanged: (v) => setState(() => gVoice = v!),
                    )
                  : DropdownButton<String>(
                      isExpanded: true,
                      value: phoneVoice,
                      hint: const Text('Voix par défaut'),
                      items: [
                        for (final v in voices)
                          DropdownMenuItem(
                              value: v['name'],
                              child: Text(v['name']!,
                                  overflow: TextOverflow.ellipsis)),
                      ],
                      onChanged: (v) => setState(() => phoneVoice = v),
                    ),
            ),
          ]),
          const SizedBox(height: 8),
          TextField(
            controller: ctrl,
            maxLines: 10,
            style: TextStyle(fontSize: size),
            decoration: const InputDecoration(
              border: OutlineInputBorder(),
              hintText: 'Colle ou écris ton texte ici...',
            ),
          ),
          const SizedBox(height: 8),
          Wrap(spacing: 8, children: [
            OutlinedButton.icon(
                onPressed: importFile,
                icon: const Icon(Icons.file_open),
                label: const Text('Importer')),
            OutlinedButton.icon(
                onPressed: saveText,
                icon: const Icon(Icons.save),
                label: const Text('Enregistrer')),
            OutlinedButton.icon(
                onPressed: () => setState(() => ctrl.clear()),
                icon: const Icon(Icons.close),
                label: const Text('Effacer')),
          ]),
          const SizedBox(height: 12),
          Text('Vitesse ${(rate * 2).toStringAsFixed(2)}x'),
          Slider(
              value: rate,
              min: 0.25,
              max: 1.0,
              onChanged: (v) => setState(() => rate = v)),
          if (!natural) ...[
            Text('Hauteur ${pitch.toStringAsFixed(1)}'),
            Slider(
                value: pitch,
                min: 0.5,
                max: 2.0,
                onChanged: (v) => setState(() => pitch = v)),
          ],
          Text('Taille du texte ${size.round()}'),
          Slider(
              value: size,
              min: 12,
              max: 28,
              onChanged: (v) => setState(() => size = v)),
          if (busy) const LinearProgressIndicator(),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(
              child: FilledButton.icon(
                onPressed: busy ? null : (playing ? stop : speak),
                icon: Icon(playing ? Icons.stop : Icons.play_arrow),
                label: Text(playing ? 'Stop' : 'Lire'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: FilledButton.tonalIcon(
                onPressed: busy ? null : download,
                icon: const Icon(Icons.download),
                label: const Text('Télécharger'),
              ),
            ),
          ]),
        ],
      ),
    );
  }
}
