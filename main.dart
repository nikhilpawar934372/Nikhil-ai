import 'dart:async';
import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

const kPassHash = '57de6f4533b3192be3c5b6c90fd1b437e318cd32df0661a7076c96da5bf94108';
const secure = FlutterSecureStorage();
const kGreen = Color(0xFF10A37F);

class Prov {
  final String id, name, url, defModel;
  const Prov(this.id, this.name, this.url, this.defModel);
}

const provs = [
  Prov('gemini', 'Gemini', 'https://generativelanguage.googleapis.com/v1beta/openai/chat/completions', 'gemini-2.5-flash'),
  Prov('groq', 'Groq', 'https://api.groq.com/openai/v1/chat/completions', 'llama-3.3-70b-versatile'),
  Prov('nvidia', 'NVIDIA', 'https://integrate.api.nvidia.com/v1/chat/completions', 'meta/llama-3.3-70b-instruct'),
];

class Chat {
  String id, title;
  List<Map<String, String>> msgs;
  Chat(this.id, this.title, this.msgs);
  Map<String, dynamic> toJson() => {'id': id, 'title': title, 'msgs': msgs};
  static Chat fromJson(Map j) => Chat(j['id'], j['title'],
      (j['msgs'] as List).map((e) => Map<String, String>.from(e)).toList());
}

class Store {
  static late SharedPreferences p;
  static Map<String, String> keys = {};
  static Map<String, String> models = {};
  static String active = 'gemini';
  static String system =
      'You are a helpful assistant. Reply in the same language as the user (Hindi, Hinglish or English). Use markdown and code blocks when useful.';
  static List<Chat> chats = [];

  static Future<void> load() async {
    p = await SharedPreferences.getInstance();
    for (final v in provs) {
      keys[v.id] = await secure.read(key: 'key_${v.id}') ?? '';
      models[v.id] = p.getString('model_${v.id}') ?? v.defModel;
    }
    active = p.getString('active') ?? 'gemini';
    system = p.getString('system') ?? system;
    final raw = p.getString('chats');
    if (raw != null) {
      chats = (jsonDecode(raw) as List).map((e) => Chat.fromJson(e)).toList();
    }
  }

  static void saveChats() =>
      p.setString('chats', jsonEncode(chats.map((c) => c.toJson()).toList()));
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Store.load();
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});
  @override
  Widget build(BuildContext c) => MaterialApp(
        debugShowCheckedModeBanner: false,
        title: 'Nikhil AI',
        theme: ThemeData.dark(useMaterial3: true).copyWith(
          scaffoldBackgroundColor: const Color(0xFF0E0E10),
          colorScheme: const ColorScheme.dark(primary: kGreen),
        ),
        home: const Gate(),
      );
}

// ---------- Password lock ----------
class Gate extends StatefulWidget {
  const Gate({super.key});
  @override
  State<Gate> createState() => _GateS();
}

class _GateS extends State<Gate> with WidgetsBindingObserver {
  bool ok = false, hide = true;
  final pw = TextEditingController();
  int fails = 0;
  DateTime? until;
  String err = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.paused && ok) {
      Navigator.of(context).popUntil((r) => r.isFirst);
      setState(() => ok = false);
    }
  }

  void submit() {
    if (until != null && DateTime.now().isBefore(until!)) {
      setState(() => err = 'Ruko, ${until!.difference(DateTime.now()).inSeconds + 1} sec baad try karo');
      return;
    }
    final h = sha256.convert(utf8.encode(pw.text)).toString();
    if (h == kPassHash) {
      setState(() {
        ok = true;
        fails = 0;
        err = '';
        pw.clear();
      });
    } else {
      fails++;
      if (fails >= 5) {
        until = DateTime.now().add(const Duration(seconds: 30));
        fails = 0;
      }
      pw.clear();
      setState(() => err = 'Galat password');
    }
  }

  @override
  Widget build(BuildContext c) => Stack(children: [
        const ChatScreen(),
        if (!ok)
          Positioned.fill(
            child: Scaffold(
              body: SafeArea(
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(28),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      const Icon(Icons.lock_rounded, size: 56, color: kGreen),
                      const SizedBox(height: 16),
                      const Text('Password daalo', style: TextStyle(fontSize: 20)),
                      const SizedBox(height: 20),
                      TextField(
                        controller: pw,
                        obscureText: hide,
                        autocorrect: false,
                        enableSuggestions: false,
                        onSubmitted: (_) => submit(),
                        decoration: InputDecoration(
                          border: const OutlineInputBorder(),
                          errorText: err.isEmpty ? null : err,
                          suffixIcon: IconButton(
                            icon: Icon(hide ? Icons.visibility : Icons.visibility_off),
                            onPressed: () => setState(() => hide = !hide),
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton(onPressed: submit, child: const Padding(padding: EdgeInsets.all(12), child: Text('Unlock'))),
                      ),
                    ]),
                  ),
                ),
              ),
            ),
          ),
      ]);
}

// ---------- Chat ----------
class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key});
  @override
  State<ChatScreen> createState() => _ChatS();
}

class _ChatS extends State<ChatScreen> {
  late Chat chat = _fresh();
  final input = TextEditingController();
  final scroll = ScrollController();
  http.Client? client;
  bool busy = false;

  Chat _fresh() => Chat(DateTime.now().microsecondsSinceEpoch.toString(), 'Nayi chat', []);

  void newChat() {
    if (busy) return;
    setState(() => chat = _fresh());
  }

  void toBottom() => WidgetsBinding.instance.addPostFrameCallback((_) {
        if (scroll.hasClients) scroll.jumpTo(scroll.position.maxScrollExtent);
      });

  void stop() {
    busy = false;
    client?.close();
    setState(() {});
  }

  Future<void> send() async {
    final t = input.text.trim();
    if (t.isEmpty || busy) return;
    input.clear();
    final c = chat;
    if (!Store.chats.contains(c)) Store.chats.insert(0, c);
    if (c.msgs.isEmpty) c.title = t.length > 30 ? '${t.substring(0, 30)}…' : t;
    c.msgs.add({'role': 'user', 'content': t});
    final pv = provs.firstWhere((v) => v.id == Store.active);
    final key = Store.keys[pv.id]!.trim();
    if (key.isEmpty) {
      c.msgs.add({'role': 'assistant', 'content': '⚠️ ${pv.name} ki API key nahi hai. Upar ⚙️ Settings mein jaakar key daalo.'});
      Store.saveChats();
      setState(() {});
      toBottom();
      return;
    }
    c.msgs.add({'role': 'assistant', 'content': ''});
    final idx = c.msgs.length - 1;
    setState(() => busy = true);
    toBottom();
    client = http.Client();
    try {
      final req = http.Request('POST', Uri.parse(pv.url))
        ..headers.addAll({'Authorization': 'Bearer $key', 'Content-Type': 'application/json'})
        ..body = jsonEncode({
          'model': Store.models[pv.id],
          'stream': true,
          'messages': [
            {'role': 'system', 'content': Store.system},
            ...c.msgs.sublist(0, idx).where((m) => m['content']!.isNotEmpty && !m['content']!.startsWith('⚠️')),
          ],
        });
      final res = await client!.send(req).timeout(const Duration(seconds: 45));
      if (res.statusCode != 200) {
        final body = await res.stream.bytesToString();
        throw 'Error ${res.statusCode}: ${body.length > 300 ? body.substring(0, 300) : body}';
      }
      await for (final line in res.stream.transform(utf8.decoder).transform(const LineSplitter())) {
        if (!line.startsWith('data:')) continue;
        final d = line.substring(5).trim();
        if (d == '[DONE]') break;
        try {
          final delta = jsonDecode(d)['choices'][0]['delta']['content'];
          if (delta is String && delta.isNotEmpty) {
            c.msgs[idx]['content'] = c.msgs[idx]['content']! + delta;
            if (mounted) setState(() {});
            toBottom();
          }
        } catch (_) {}
      }
      if (c.msgs[idx]['content']!.isEmpty) c.msgs[idx]['content'] = '(khaali jawab aaya)';
    } catch (e) {
      if (busy) {
        final cur = c.msgs[idx]['content']!;
        c.msgs[idx]['content'] = '$cur${cur.isEmpty ? '' : '\n\n'}⚠️ $e';
      }
    }
    client?.close();
    Store.saveChats();
    if (mounted) setState(() => busy = false);
    toBottom();
  }

  @override
  Widget build(BuildContext context) {
    final c = chat;
    return Scaffold(
      appBar: AppBar(
        backgroundColor: const Color(0xFF0E0E10),
        title: PopupMenuButton<String>(
          onSelected: (v) {
            Store.active = v;
            Store.p.setString('active', v);
            setState(() {});
          },
          itemBuilder: (_) => [for (final v in provs) PopupMenuItem(value: v.id, child: Text(v.name))],
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Text(provs.firstWhere((v) => v.id == Store.active).name),
            const Icon(Icons.arrow_drop_down),
          ]),
        ),
        actions: [
          IconButton(icon: const Icon(Icons.add_comment_outlined), onPressed: newChat),
          IconButton(
            icon: const Icon(Icons.settings_outlined),
            onPressed: () async {
              await Navigator.push(context, MaterialPageRoute(builder: (_) => const SettingsScreen()));
              setState(() {});
            },
          ),
        ],
      ),
      drawer: Drawer(
        child: SafeArea(
          child: ListView(children: [
            ListTile(
              leading: const Icon(Icons.add),
              title: const Text('Nayi chat'),
              onTap: () {
                Navigator.pop(context);
                newChat();
              },
            ),
            for (final x in Store.chats)
              ListTile(
                title: Text(x.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                selected: x == c,
                onTap: () {
                  if (busy) return;
                  Navigator.pop(context);
                  setState(() => chat = x);
                  toBottom();
                },
                trailing: IconButton(
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () {
                    if (busy) return;
                    Store.chats.remove(x);
                    Store.saveChats();
                    if (x == c) chat = _fresh();
                    setState(() {});
                  },
                ),
              ),
          ]),
        ),
      ),
      body: Column(children: [
        Expanded(
          child: c.msgs.isEmpty
              ? const Center(child: Text('Kuch bhi poocho…', style: TextStyle(color: Colors.white54, fontSize: 18)))
              : ListView.builder(
                  controller: scroll,
                  padding: const EdgeInsets.all(12),
                  itemCount: c.msgs.length,
                  itemBuilder: (_, i) => Bubble(c.msgs[i], busy && i == c.msgs.length - 1),
                ),
        ),
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 4, 10, 8),
            child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
              Expanded(
                child: TextField(
                  controller: input,
                  minLines: 1,
                  maxLines: 6,
                  decoration: InputDecoration(
                    hintText: 'Message likho',
                    filled: true,
                    fillColor: const Color(0xFF1E1E22),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(24), borderSide: BorderSide.none),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              CircleAvatar(
                backgroundColor: kGreen,
                child: IconButton(
                  icon: Icon(busy ? Icons.stop : Icons.arrow_upward, color: Colors.white),
                  onPressed: busy ? stop : send,
                ),
              ),
            ]),
          ),
        ),
      ]),
    );
  }
}

class Bubble extends StatelessWidget {
  final Map<String, String> m;
  final bool typing;
  const Bubble(this.m, this.typing, {super.key});

  @override
  Widget build(BuildContext context) {
    final user = m['role'] == 'user';
    final text = m['content']!;
    final parts = text.split('```');
    final kids = <Widget>[];
    for (var i = 0; i < parts.length; i++) {
      final s = parts[i];
      if (i.isOdd) {
        final nl = s.indexOf('\n');
        final code = (nl >= 0 ? s.substring(nl + 1) : s).trimRight();
        kids.add(Container(
          width: double.infinity,
          margin: const EdgeInsets.symmetric(vertical: 6),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(color: Colors.black, borderRadius: BorderRadius.circular(8)),
          child: SelectableText(code, style: const TextStyle(fontFamily: 'monospace', fontSize: 13)),
        ));
      } else if (s.trim().isNotEmpty) {
        kids.add(SelectableText(s.trim(), style: const TextStyle(fontSize: 15.5, height: 1.4)));
      }
    }
    if (typing && text.isEmpty) kids.add(const Text('…'));
    return Align(
      alignment: user ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 6),
        padding: user ? const EdgeInsets.symmetric(horizontal: 14, vertical: 10) : EdgeInsets.zero,
        constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * (user ? 0.8 : 1)),
        decoration: user ? BoxDecoration(color: const Color(0xFF2A2A30), borderRadius: BorderRadius.circular(18)) : null,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          ...kids,
          if (!user && !typing && text.isNotEmpty)
            InkWell(
              onTap: () {
                Clipboard.setData(ClipboardData(text: text));
                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Copy ho gaya'), duration: Duration(seconds: 1)));
              },
              child: const Padding(padding: EdgeInsets.only(top: 4), child: Icon(Icons.copy, size: 16, color: Colors.white38)),
            ),
        ]),
      ),
    );
  }
}

// ---------- Settings ----------
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});
  @override
  State<SettingsScreen> createState() => _SetS();
}

class _SetS extends State<SettingsScreen> {
  final kc = {for (final v in provs) v.id: TextEditingController(text: Store.keys[v.id])};
  final mc = {for (final v in provs) v.id: TextEditingController(text: Store.models[v.id])};
  final sc = TextEditingController(text: Store.system);
  final show = <String, bool>{};

  Future<void> save() async {
    for (final v in provs) {
      Store.keys[v.id] = kc[v.id]!.text.trim();
      await secure.write(key: 'key_${v.id}', value: Store.keys[v.id]);
      final m = mc[v.id]!.text.trim();
      Store.models[v.id] = m.isEmpty ? v.defModel : m;
      await Store.p.setString('model_${v.id}', Store.models[v.id]!);
    }
    Store.system = sc.text;
    await Store.p.setString('system', Store.system);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Save ho gaya')));
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Settings')),
        body: ListView(padding: const EdgeInsets.all(16), children: [
          for (final v in provs) ...[
            Text(v.name, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            TextField(
              controller: kc[v.id],
              obscureText: !(show[v.id] ?? false),
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: '${v.name} API key',
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  icon: Icon((show[v.id] ?? false) ? Icons.visibility_off : Icons.visibility),
                  onPressed: () => setState(() => show[v.id] = !(show[v.id] ?? false)),
                ),
              ),
            ),
            const SizedBox(height: 8),
            TextField(controller: mc[v.id], autocorrect: false, decoration: const InputDecoration(labelText: 'Model', border: OutlineInputBorder())),
            const SizedBox(height: 20),
          ],
          TextField(controller: sc, maxLines: 4, decoration: const InputDecoration(labelText: 'System prompt', border: OutlineInputBorder())),
          const SizedBox(height: 20),
          FilledButton(onPressed: save, child: const Padding(padding: EdgeInsets.all(12), child: Text('Save'))),
        ]),
      );
}
