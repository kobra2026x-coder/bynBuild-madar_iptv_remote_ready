import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';

void main() => runApp(const IptvApp());

const _bg = Color(0xFF09111F);
const _panel = Color(0xFF111D30);
const _accent = Color(0xFF31D0AA);

enum SourceKind { m3u, xtream }
enum MediaKind { live, movies, series }

class PlaylistSource {
  final SourceKind kind;
  final String name, url, username, password;
  const PlaylistSource({required this.kind, required this.name, required this.url, this.username = '', this.password = ''});
  Map<String, dynamic> toJson() => {'kind': kind.name, 'name': name, 'url': url, 'username': username, 'password': password};
  factory PlaylistSource.fromJson(Map<String, dynamic> j) => PlaylistSource(
    kind: SourceKind.values.firstWhere((e) => e.name == j['kind'], orElse: () => SourceKind.m3u),
    name: j['name'] ?? 'قائمتي', url: j['url'] ?? '', username: j['username'] ?? '', password: j['password'] ?? '');
}

class MediaEntry {
  final String title, url, logo, group, id, extension;
  final MediaKind kind;
  const MediaEntry({required this.title, required this.url, required this.kind, this.logo = '', this.group = '', this.id = '', this.extension = ''});
}

class IptvApp extends StatelessWidget {
  const IptvApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'مدار IPTV', debugShowCheckedModeBanner: false,
    builder: (context, child) => Shortcuts(shortcuts: const {
      SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
      SingleActivator(LogicalKeyboardKey.gameButtonA): ActivateIntent(),
    }, child: child ?? const SizedBox.shrink()),
    theme: ThemeData(useMaterial3: true, brightness: Brightness.dark, scaffoldBackgroundColor: _bg,
      colorScheme: ColorScheme.fromSeed(seedColor: _accent, brightness: Brightness.dark), fontFamily: 'Roboto',
      inputDecorationTheme: InputDecorationTheme(
        filled: true, fillColor: _panel, border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
        focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: _accent))),
    ), home: const HomeScreen());
}

class HomeScreen extends StatefulWidget { const HomeScreen({super.key}); @override State<HomeScreen> createState() => _HomeScreenState(); }

class _HomeScreenState extends State<HomeScreen> {
  PlaylistSource? source;
  MediaKind kind = MediaKind.live;
  List<MediaEntry> entries = [];
  List<String> categories = [];
  String selectedCategory = 'الكل', search = '';
  bool loading = false;
  String? error;
  final searchController = TextEditingController();

  @override
  void initState() { super.initState(); _restore(); }
  @override
  void dispose() { searchController.dispose(); super.dispose(); }
  Future<void> _restore() async {
    final p = await SharedPreferences.getInstance(); final raw = p.getString('iptv_source');
    if (raw != null) {
      try { source = PlaylistSource.fromJson(jsonDecode(raw)); if (mounted) { setState(() {}); await _connect(); } } catch (_) {}
    }
  }
  Future<void> _save(PlaylistSource s) async {
    source = s; final p = await SharedPreferences.getInstance(); await p.setString('iptv_source', jsonEncode(s.toJson()));
    if (mounted) { setState(() { entries = []; categories = []; selectedCategory = 'الكل'; error = null; }); }
    await _connect();
  }

  Future<void> _connect() async {
    final s = source; if (s == null) { _editSource(); return; }
    setState(() { loading = true; error = null; entries = []; categories = []; selectedCategory = 'الكل'; });
    try {
      if (s.kind == SourceKind.m3u) {
        final r = await http.get(Uri.parse(s.url)).timeout(const Duration(seconds: 35));
        if (r.statusCode < 200 || r.statusCode >= 300) throw Exception('تعذّر تحميل القائمة (HTTP ${r.statusCode})');
        final parsed = _parseM3u(utf8.decode(r.bodyBytes, allowMalformed: true));
        if (parsed.isEmpty) throw Exception('لم نعثر على قنوات في القائمة. تحقق من رابط M3U.');
        entries = parsed; categories = parsed.map((e) => e.group).where((e) => e.isNotEmpty).toSet().toList()..sort();
      } else {
        kind = MediaKind.live;
        await _checkXtream();
        await _loadXtreamKind(MediaKind.live);
        return;
      }
    } catch (e) { error = _friendlyError(e); }
    if (mounted) setState(() { loading = false; });
  }

  Future<List<dynamic>> _xtream(String action) async {
    final s = source!; final uri = Uri.parse(s.url.endsWith('/') ? s.url : '${s.url}/').resolve('player_api.php')
      .replace(queryParameters: {'username': s.username, 'password': s.password, 'action': action});
    final r = await http.get(uri).timeout(const Duration(seconds: 25));
    if (r.statusCode < 200 || r.statusCode >= 300) throw Exception('تعذّر الاتصال بالخادم (HTTP ${r.statusCode})');
    final decoded = jsonDecode(utf8.decode(r.bodyBytes, allowMalformed: true));
    if (decoded is List) return decoded;
    if (decoded is Map && decoded['user_info'] != null && decoded['user_info']['auth'] == 0) throw Exception('بيانات الدخول غير صحيحة.');
    throw Exception('استجابة غير متوقعة من خادم Xtream.');
  }

  Future<void> _checkXtream() async {
    final s = source!;
    final uri = Uri.parse(s.url.endsWith('/') ? s.url : '${s.url}/').resolve('player_api.php')
      .replace(queryParameters: {'username': s.username, 'password': s.password});
    final r = await http.get(uri).timeout(const Duration(seconds: 25));
    if (r.statusCode < 200 || r.statusCode >= 300) throw Exception('تعذّر الاتصال بالخادم (HTTP ${r.statusCode})');
    final data = jsonDecode(utf8.decode(r.bodyBytes, allowMalformed: true));
    if (data is! Map || data['user_info'] == null) throw Exception('استجابة غير متوقعة من خادم Xtream.');
    if ('${data['user_info']['auth']}' == '0') throw Exception('بيانات الدخول غير صحيحة.');
  }

  String _streamUrl(PlaylistSource s, MediaKind k, String id, String ext) {
    final segment = k == MediaKind.live ? 'live' : k == MediaKind.movies ? 'movie' : 'series';
    return '${s.url.replaceFirst(RegExp(r'/+$'), '')}/$segment/${Uri.encodeComponent(s.username)}/${Uri.encodeComponent(s.password)}/$id.$ext';
  }

  List<MediaEntry> _parseM3u(String text) {
    final result = <MediaEntry>[]; String title = '', logo = '', group = ''; MediaKind media = MediaKind.live;
    for (final raw in const LineSplitter().convert(text)) {
      final line = raw.trim();
      if (line.startsWith('#EXTINF')) {
        final comma = line.indexOf(','); final info = comma >= 0 ? line.substring(0, comma) : line;
        title = comma >= 0 ? line.substring(comma + 1).trim() : _attr(info, 'tvg-name');
        logo = _attr(info, 'tvg-logo'); group = _attr(info, 'group-title');
        final test = '$group $title'.toLowerCase();
        media = (test.contains('series') || test.contains('مسلسل')) ? MediaKind.series :
          (test.contains('movie') || test.contains('film') || test.contains('أفلام') || test.contains('افلام')) ? MediaKind.movies : MediaKind.live;
      } else if (line.isNotEmpty && !line.startsWith('#') && title.isNotEmpty) {
        result.add(MediaEntry(title: title, url: line, logo: logo, group: group, kind: media)); title = ''; logo = ''; group = '';
      }
    }
    return result;
  }
  String _attr(String line, String key) => RegExp('$key="([^"]*)"', caseSensitive: false).firstMatch(line)?.group(1) ?? '';
  String _friendlyError(Object e) {
    final s = e.toString();
    if (s.contains('SocketException') || s.contains('Failed host lookup')) return 'لا يوجد اتصال بالخادم. تحقق من الإنترنت أو عنوان القائمة.';
    if (s.contains('TimeoutException')) return 'انتهت مهلة الاتصال. حاول مرة أخرى.';
    return s.replaceFirst('Exception: ', '');
  }

  void _showKind(MediaKind k, {bool change = true}) {
    if (change) setState(() { kind = k; selectedCategory = 'الكل'; });
    if (source?.kind == SourceKind.xtream) {
      setState(() { entries = []; categories = []; loading = true; error = null; });
      _loadXtreamKind(k);
    }
  }
  Future<void> _loadXtreamKind(MediaKind k) async {
    try {
      final action = k == MediaKind.live ? 'get_live_streams' : k == MediaKind.movies ? 'get_vod_streams' : 'get_series';
      final catsAction = k == MediaKind.live ? 'get_live_categories' : k == MediaKind.movies ? 'get_vod_categories' : 'get_series_categories';
      final data = await Future.wait([_xtream(action), _xtream(catsAction)]);
      final cats = {for (final c in data[1]) '${c['category_id']}': '${c['category_name'] ?? ''}'};
      final s = source!; final list = data[0].whereType<Map>().map((x) {
        final m = Map<String, dynamic>.from(x); final id = '${m['stream_id'] ?? m['series_id'] ?? ''}';
        final ext = '${m['container_extension'] ?? (k == MediaKind.live ? 'm3u8' : 'mp4')}';
        return MediaEntry(title: '${m['name'] ?? 'بدون اسم'}', url: _streamUrl(s, k, id, ext), kind: k, id: id, extension: ext,
          logo: '${m['stream_icon'] ?? m['cover'] ?? ''}', group: cats['${m['category_id'] ?? ''}'] ?? '');
      }).toList();
      if (mounted) setState(() { entries = list; categories = list.map((e) => e.group).where((e) => e.isNotEmpty).toSet().toList()..sort(); loading = false; });
    } catch (e) { if (mounted) setState(() { loading = false; error = _friendlyError(e); }); }
  }

  Future<void> _editSource() async {
    final result = await showDialog<PlaylistSource>(context: context, barrierDismissible: false, builder: (_) => SourceDialog(initial: source));
    if (result != null) await _save(result);
  }

  Future<void> _openEntry(MediaEntry e) async {
    if (e.kind == MediaKind.series && source?.kind == SourceKind.xtream) {
      await _openSeries(e); return;
    }
    if (e.url.isEmpty) return;
    if (!mounted) return;
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => PlayerScreen(entry: e)));
  }
  Future<void> _openSeries(MediaEntry series) async {
    setState(() { loading = true; error = null; });
    try {
      final s = source!;
      final uri = Uri.parse(s.url.endsWith('/') ? s.url : '${s.url}/').resolve('player_api.php')
        .replace(queryParameters: {'username': s.username, 'password': s.password, 'action': 'get_series_info', 'series_id': series.id});
      final r = await http.get(uri).timeout(const Duration(seconds: 25));
      if (r.statusCode < 200 || r.statusCode >= 300) throw Exception('تعذّر تحميل حلقات المسلسل.');
      final data = jsonDecode(utf8.decode(r.bodyBytes, allowMalformed: true));
      final episodes = <MediaEntry>[];
      if (data is Map && data['episodes'] is Map) {
        final seasonMap = Map<String, dynamic>.from(data['episodes']);
        final seasons = seasonMap.keys.toList()..sort((a,b) => (int.tryParse(a) ?? 0).compareTo(int.tryParse(b) ?? 0));
        for (final season in seasons) {
          for (final raw in (seasonMap[season] as List? ?? [])) {
            if (raw is Map) { final m = Map<String,dynamic>.from(raw); final id='${m['id'] ?? ''}'; final ext='${m['container_extension'] ?? 'mp4'}';
              episodes.add(MediaEntry(title: 'الموسم $season • الحلقة ${m['episode_num'] ?? ''}  ${m['title'] ?? ''}',
                url: _streamUrl(s, MediaKind.series, id, ext), kind: MediaKind.live, extension: ext)); }
          }
        }
      }
      if (!mounted) return;
      if (episodes.isEmpty) throw Exception('لا توجد حلقات متاحة لهذا المسلسل.');
      final picked = await showModalBottomSheet<MediaEntry>(context: context, isScrollControlled: true, backgroundColor: _panel,
        builder: (context) => SafeArea(child: SizedBox(height: MediaQuery.sizeOf(context).height * .72, child: Column(children: [
          Padding(padding: const EdgeInsets.all(18), child: Text(series.title, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold))),
          Expanded(child: ListView.builder(itemCount: episodes.length, itemBuilder: (_, i) => ListTile(leading: const Icon(Icons.play_circle_outline, color: _accent),
            title: Text(episodes[i].title, textDirection: TextDirection.rtl), onTap: () => Navigator.pop(context, episodes[i]))))]))));
      if (picked != null && mounted) Navigator.of(context).push(MaterialPageRoute(builder: (_) => PlayerScreen(entry: picked)));
    } catch (e) { if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_friendlyError(e)))); }
    finally { if (mounted) setState(() { loading = false; }); }
  }

  @override
  Widget build(BuildContext context) {
    final filtered = entries.where((e) => e.kind == kind && (selectedCategory == 'الكل' || e.group == selectedCategory) &&
      (search.isEmpty || e.title.toLowerCase().contains(search.toLowerCase()))).toList();
    return Directionality(textDirection: TextDirection.rtl, child: Scaffold(
      body: SafeArea(child: Column(children: [
        _header(),
        if (source != null) _tabs(),
        if (categories.isNotEmpty) _categoryBar(),
        Expanded(child: loading ? const Center(child: CircularProgressIndicator(color: _accent)) :
          error != null ? _errorPanel() : entries.isEmpty ? _emptyPanel() : _grid(filtered)),
      ])),
    ));
  }
  Widget _header() => Padding(padding: const EdgeInsets.fromLTRB(22, 14, 22, 10), child: Row(children: [
    Container(width: 44, height: 44, decoration: BoxDecoration(color: _accent.withOpacity(.14), borderRadius: BorderRadius.circular(14)),
      child: const Icon(Icons.live_tv_rounded, color: _accent, size: 26)),
    const SizedBox(width: 12), Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Text('مدار', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, height: 1.1)),
      Text(source?.name ?? 'مشاهدة التلفزيون والمحتوى', style: const TextStyle(color: Colors.white60, fontSize: 12), overflow: TextOverflow.ellipsis),
    ])),
    IconButton(tooltip: 'إضافة أو تعديل القائمة', onPressed: _editSource, icon: const Icon(Icons.add_link_rounded)),
    if (source != null) IconButton(tooltip: 'تحديث', onPressed: _connect, icon: const Icon(Icons.refresh_rounded)),
  ]));
  Widget _tabs() => Padding(padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6), child: LayoutBuilder(builder: (context, box) {
    final tabs = [_tab('مباشر', Icons.sensors_rounded, MediaKind.live), _tab('أفلام', Icons.movie_outlined, MediaKind.movies), _tab('مسلسلات', Icons.tv_outlined, MediaKind.series)];
    final searchField = TextField(controller: searchController, onChanged: (v) => setState(() => search = v),
      decoration: const InputDecoration(hintText: 'بحث', prefixIcon: Icon(Icons.search), isDense: true, contentPadding: EdgeInsets.symmetric(vertical: 10)));
    if (box.maxWidth < 620) return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Wrap(spacing: 2, runSpacing: 0, children: tabs), const SizedBox(height: 4), searchField,
    ]);
    return Row(children: [...tabs, const Spacer(), SizedBox(width: 210, child: searchField)]);
  }));
  Widget _tab(String label, IconData icon, MediaKind k) => Padding(padding: const EdgeInsetsDirectional.only(end: 8), child: ChoiceChip(
    selected: kind == k, avatar: Icon(icon, size: 18), label: Text(label), onSelected: (_) => _showKind(k),
    selectedColor: _accent.withOpacity(.22), labelStyle: TextStyle(color: kind == k ? _accent : Colors.white70, fontWeight: FontWeight.w600)));
  Widget _categoryBar() => SizedBox(height: 48, child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 4), children: [
    for (final c in ['الكل', ...categories]) Padding(padding: const EdgeInsetsDirectional.only(end: 8), child: ChoiceChip(label: Text(c), selected: selectedCategory == c,
      onSelected: (_) => setState(() => selectedCategory = c), selectedColor: _accent.withOpacity(.18), labelStyle: TextStyle(color: selectedCategory == c ? _accent : Colors.white70)))
  ]));
  Widget _errorPanel() => Center(child: Padding(padding: const EdgeInsets.all(28), child: Column(mainAxisSize: MainAxisSize.min, children: [
    const Icon(Icons.wifi_off_rounded, size: 46, color: Colors.white38), const SizedBox(height: 14), Text(error!, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white70)),
    const SizedBox(height: 14), FilledButton.icon(onPressed: _connect, icon: const Icon(Icons.refresh), label: const Text('إعادة المحاولة')),
  ])));
  Widget _emptyPanel() => Center(child: Padding(padding: const EdgeInsets.all(28), child: Column(mainAxisSize: MainAxisSize.min, children: [
    Icon(source == null ? Icons.playlist_add_rounded : Icons.live_tv_outlined, size: 58, color: _accent.withOpacity(.8)), const SizedBox(height: 16),
    Text(source == null ? 'ابدأ بإضافة قائمة IPTV' : 'لا توجد عناصر هنا بعد', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
    const SizedBox(height: 8), Text(source == null ? 'أضف رابط M3U أو بيانات Xtream للبدء.' : 'اختر تصنيفًا آخر أو حدّث القائمة.', style: const TextStyle(color: Colors.white60)),
    if (source == null) Padding(padding: const EdgeInsets.only(top: 18), child: FilledButton.icon(onPressed: _editSource, icon: const Icon(Icons.add), label: const Text('إضافة قائمة'))),
  ])));
  Widget _grid(List<MediaEntry> list) => LayoutBuilder(builder: (context, box) {
    if (list.isEmpty) return Center(child: Text(search.isNotEmpty ? 'لا توجد نتائج مطابقة.' : 'لا توجد عناصر في هذا القسم.',
      style: const TextStyle(color: Colors.white60, fontSize: 16)));
    final width = box.maxWidth; final columns = width >= 1200 ? 6 : width >= 850 ? 5 : width >= 600 ? 4 : width >= 390 ? 3 : 2;
    return FocusTraversalGroup(policy: ReadingOrderTraversalPolicy(), child: GridView.builder(
      padding: const EdgeInsets.fromLTRB(18, 12, 18, 24), gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: columns, mainAxisSpacing: 14, crossAxisSpacing: 14, childAspectRatio: kind == MediaKind.live ? 1.35 : .78),
      itemCount: list.length, itemBuilder: (_, i) => _MediaCard(entry: list[i], autofocus: i == 0 && box.maxWidth >= 700, onTap: () => _openEntry(list[i]))));
  });
}

class _MediaCard extends StatefulWidget {
  final MediaEntry entry; final VoidCallback onTap;
  final bool autofocus;
  const _MediaCard({required this.entry, required this.onTap, this.autofocus = false});
  @override State<_MediaCard> createState() => _MediaCardState();
}
class _MediaCardState extends State<_MediaCard> {
  bool focused = false;
  @override Widget build(BuildContext context) => Card(
    clipBehavior: Clip.antiAlias, elevation: focused ? 10 : 2,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: BorderSide(color: focused ? _accent : Colors.transparent, width: focused ? 3 : 0)),
    child: InkWell(onTap: widget.onTap, autofocus: widget.autofocus, onFocusChange: (value) { if (focused != value) setState(() => focused = value); }, focusColor: _accent.withOpacity(.18),
    child: Stack(fit: StackFit.expand, children: [
      if (widget.entry.logo.isNotEmpty) Image.network(widget.entry.logo, fit: BoxFit.cover, errorBuilder: (_, __, ___) => _fallback()),
      if (widget.entry.logo.isEmpty) _fallback(),
      DecoratedBox(decoration: BoxDecoration(gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
        colors: [Colors.black.withOpacity(.04), Colors.black.withOpacity(.84)], stops: const [0.32, 1]))),
      PositionedDirectional(start: 10, end: 10, bottom: 10, child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        if (widget.entry.group.isNotEmpty) Text(widget.entry.group, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: _accent, fontSize: 10)),
        Text(widget.entry.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
      ])),
      if (widget.entry.kind == MediaKind.live) const PositionedDirectional(top: 9, start: 9, child: Icon(Icons.play_circle_fill, color: _accent, size: 23)),
    ])));
  Widget _fallback() => Container(color: const Color(0xFF17263B), child: Center(child: Icon(
    widget.entry.kind == MediaKind.live ? Icons.live_tv_rounded : widget.entry.kind == MediaKind.movies ? Icons.local_movies_rounded : Icons.video_library_rounded,
    size: 36, color: Colors.white24)));
}

class SourceDialog extends StatefulWidget {
  final PlaylistSource? initial; const SourceDialog({super.key, this.initial});
  @override State<SourceDialog> createState() => _SourceDialogState();
}
class _SourceDialogState extends State<SourceDialog> {
  late SourceKind kind; late final TextEditingController name, url, user, pass; final form = GlobalKey<FormState>();
  @override void initState() { super.initState(); final s=widget.initial; kind=s?.kind ?? SourceKind.m3u; name=TextEditingController(text:s?.name ?? 'قائمتي'); url=TextEditingController(text:s?.url ?? ''); user=TextEditingController(text:s?.username ?? ''); pass=TextEditingController(text:s?.password ?? ''); }
  @override void dispose() { name.dispose(); url.dispose(); user.dispose(); pass.dispose(); super.dispose(); }
  @override Widget build(BuildContext context) => Directionality(textDirection: TextDirection.rtl, child: AlertDialog(
    title: const Text('إضافة مصدر IPTV'), content: SizedBox(width: 440, child: SingleChildScrollView(child: Form(key: form, child: Column(mainAxisSize: MainAxisSize.min, children: [
      SegmentedButton<SourceKind>(segments: const [ButtonSegment(value: SourceKind.m3u, label: Text('رابط M3U'), icon: Icon(Icons.link)), ButtonSegment(value: SourceKind.xtream, label: Text('Xtream'), icon: Icon(Icons.dns))],
        selected: {kind}, onSelectionChanged: (s) => setState(() => kind=s.first)),
      const SizedBox(height: 14), TextFormField(controller:name, decoration: const InputDecoration(labelText:'اسم القائمة', prefixIcon:Icon(Icons.label_outline)), validator:(v)=>v==null||v.trim().isEmpty?'أدخل اسمًا للقائمة':null),
      const SizedBox(height: 10), TextFormField(controller:url, keyboardType: TextInputType.url, decoration: InputDecoration(labelText:kind==SourceKind.m3u?'رابط قائمة M3U':'عنوان الخادم (URL)', hintText:kind==SourceKind.m3u?'https://example.com/list.m3u':'http://server:port', prefixIcon:const Icon(Icons.language)),
        validator:(v){if(v==null||v.trim().isEmpty)return'أدخل الرابط'; final u=Uri.tryParse(v.trim()); if(u==null||!u.hasScheme||u.host.isEmpty)return'أدخل رابطًا صحيحًا يبدأ بـ http:// أو https://'; return null;}),
      if(kind==SourceKind.xtream) ...[const SizedBox(height:10), TextFormField(controller:user, decoration:const InputDecoration(labelText:'اسم المستخدم',prefixIcon:Icon(Icons.person_outline)), validator:(v)=>kind==SourceKind.xtream&&(v==null||v.isEmpty)?'أدخل اسم المستخدم':null),
        const SizedBox(height:10), TextFormField(controller:pass, obscureText:true, decoration:const InputDecoration(labelText:'كلمة المرور',prefixIcon:Icon(Icons.lock_outline)), validator:(v)=>kind==SourceKind.xtream&&(v==null||v.isEmpty)?'أدخل كلمة المرور':null)],
    ])))), actions: [TextButton(onPressed:()=>Navigator.pop(context), child:const Text('إلغاء')), FilledButton(onPressed:(){if(form.currentState!.validate()) Navigator.pop(context, PlaylistSource(kind:kind,name:name.text.trim(),url:url.text.trim().replaceFirst(RegExp(r'/+$'),''),username:user.text.trim(),password:pass.text));}, child:const Text('حفظ واتصال'))]));
}

class PlayerScreen extends StatefulWidget { final MediaEntry entry; const PlayerScreen({super.key, required this.entry}); @override State<PlayerScreen> createState()=>_PlayerScreenState(); }
class _PlayerScreenState extends State<PlayerScreen> {
  VideoPlayerController? controller; String? error;
  @override void initState(){super.initState(); SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft,DeviceOrientation.landscapeRight,DeviceOrientation.portraitUp]); _start();}
  Future<void> _start() async {
    try { final c=VideoPlayerController.networkUrl(Uri.parse(widget.entry.url)); controller=c; await c.initialize().timeout(const Duration(seconds:30)); await c.play(); c.addListener(_listen); if(mounted)setState((){}); }
    catch(e){if(mounted)setState(()=>error=e.toString().replaceFirst('Exception: ',''));}
  }
  void _listen(){if(mounted)setState((){});}
  @override void dispose(){controller?.removeListener(_listen); controller?.dispose(); SystemChrome.setPreferredOrientations(DeviceOrientation.values); super.dispose();}
  KeyEventResult _remoteKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.select || key == LogicalKeyboardKey.gameButtonA || key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter || key == LogicalKeyboardKey.space) {
      final c = controller;
      if (c != null && c.value.isInitialized) { c.value.isPlaying ? c.pause() : c.play(); return KeyEventResult.handled; }
    }
    if (key == LogicalKeyboardKey.arrowLeft || key == LogicalKeyboardKey.arrowRight) {
      final c = controller;
      if (c != null && c.value.isInitialized && c.value.duration > Duration.zero) {
        final delta = key == LogicalKeyboardKey.arrowRight ? const Duration(seconds: 10) : const Duration(seconds: -10);
        final target = c.value.position + delta;
        c.seekTo(target < Duration.zero ? Duration.zero : target > c.value.duration ? c.value.duration : target);
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }
  @override Widget build(BuildContext context)=>Focus(autofocus:true,onKeyEvent:_remoteKey,child:Directionality(textDirection:TextDirection.rtl,child:Scaffold(backgroundColor:Colors.black,body:SafeArea(child:Stack(children:[
    Center(child:error!=null?Padding(padding:const EdgeInsets.all(24),child:Column(mainAxisSize:MainAxisSize.min,children:[const Icon(Icons.error_outline,color:Colors.white70,size:48),const SizedBox(height:12),Text('تعذّر تشغيل البث\n$error',textAlign:TextAlign.center),const SizedBox(height:12),FilledButton(onPressed:()=>Navigator.pop(context),child:const Text('رجوع'))]))
      : controller?.value.isInitialized==true?AspectRatio(aspectRatio:controller!.value.aspectRatio,child:VideoPlayer(controller!)):const CircularProgressIndicator(color:_accent)),
    PositionedDirectional(top:4,start:4,child:IconButton(onPressed:()=>Navigator.pop(context),icon:const Icon(Icons.arrow_back))),
    if(error==null&&controller?.value.isInitialized==true) PositionedDirectional(bottom:12,start:12,end:12,child:Row(children:[
      IconButton(onPressed:()=>controller!.value.isPlaying?controller!.pause():controller!.play(),icon:Icon(controller!.value.isPlaying?Icons.pause:Icons.play_arrow,size:30)),
      Expanded(child:VideoProgressIndicator(controller!,allowScrubbing:true,padding:const EdgeInsets.symmetric(horizontal:8))),
      Text(_duration(controller!.value.position)),
    ])),
    PositionedDirectional(top:14,end:16,child:Text(widget.entry.title,style:const TextStyle(shadows:[Shadow(blurRadius:6,color:Colors.black)],fontWeight:FontWeight.w600))),
  ])))));
  String _duration(Duration d)=>'${d.inMinutes.remainder(60).toString().padLeft(2,'0')}:${d.inSeconds.remainder(60).toString().padLeft(2,'0')}';
}
