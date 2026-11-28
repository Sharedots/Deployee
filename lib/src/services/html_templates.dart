// Derived from HttpServe (Apache-2.0). Modified for DePloyee.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../models/server_config.dart';

/// A single row of a generated directory index.
class DirEntryInfo {
  final String name;
  final bool isDir;
  final int size;
  final DateTime modified;

  const DirEntryInfo({
    required this.name,
    required this.isDir,
    required this.size,
    required this.modified,
  });
}

/// Every page the server renders itself: the Apache-style auto-index, the
/// sign-in page, the error documents and the starter site.
///
/// All of them share one stylesheet and one header treatment so the browser
/// experience matches the app's console UI exactly.
class HtmlTemplates {
  const HtmlTemplates._();

  // -----------------------------------------------------------------------
  // Brand
  // -----------------------------------------------------------------------

  /// Inline SVG of the DePloyee mark, identical to the launcher icon.
  ///
  /// [id] must be unique per page: the gradient and mask are referenced by id.
  static String logoSvg({
    double size = 38,
    String id = 'hs',
    String accent = '#10b981',
    String accent2 = '#38bdf8',
  }) {
    return '''<svg class="hs-logo" width="$size" height="$size" viewBox="0 0 100 100" role="img" aria-label="DePloyee">
  <defs>
    <linearGradient id="${id}g" gradientUnits="userSpaceOnUse" x1="8" y1="5" x2="92" y2="97">
      <stop offset="0" stop-color="$accent"/>
      <stop offset="1" stop-color="$accent2"/>
    </linearGradient>
    <mask id="${id}m">
      <rect width="100" height="100" fill="black"/>
      <rect x="16" y="62" width="68" height="15" rx="6" fill="white"/>
      <rect x="16" y="82" width="68" height="15" rx="6" fill="white"/>
      <circle cx="27" cy="69.5" r="3.6" fill="black"/>
      <circle cx="27" cy="89.5" r="3.6" fill="black"/>
    </mask>
  </defs>
  <g fill="none" stroke="url(#${id}g)" stroke-width="9" stroke-linecap="round">
    <path d="M12.686 30.684 A44 44 0 0 1 87.314 30.684"/>
    <path d="M27.103 39.692 A27 27 0 0 1 72.897 39.692"/>
  </g>
  <rect width="100" height="100" fill="url(#${id}g)" mask="url(#${id}m)"/>
</svg>''';
  }

  /// The mark again as a 32x32 ICO, served at `/favicon.ico` when the site
  /// does not carry one of its own.
  ///
  /// A browser requests that path unprompted on the first visit to any origin.
  /// Without something to answer with, every visit opens with a logged 404 and
  /// a bumped error counter for a file nobody asked for.
  static Uint8List get faviconIco => _favicon ??= base64Decode(_faviconBase64);
  static Uint8List? _favicon;

  static const String _faviconBase64 =
      'AAABAAEAICAAAAEAIAAZBAAAFgAAAIlQTkcNChoKAAAADUlIRFIAAAAgAAAAIAgGAAAAc3p6'
      '9AAAA+BJREFUeNrt1s9Tk0ccx3Fu3Lw9FMuDYB4oZhF/xPbAjRs3/gJv3rx5y3/ALdOitFjb'
      '6VCt4tafWGnc3TT+gIhitNS1VtuqJZ2Ok+m0k1tu2/dDgnmkBBJsZ3TGZ+Zzgp3X/vjud9PS'
      '8iZ+7epoKxFb1THyuXhXfSE61GTr/4q2qSODbWp8/B31iQV37eqYA3fgZNJ1qOPOV19ZX50a'
      '71SnB/9DeGykTR224A7crYOTUw7cbVNfk7O2S58f2TTsqY88kgZ3a+AF8DS4BJfgafBCBHfg'
      'rltfdNv1pXRMX/aaxQUprsIL4Mmt6rOg3jjwADwJXqji5LKL6W+Lgb4iGsQ/TICXIni5XU0c'
      'alefNlxk3Xq6FfzQdj1Tjum0C7QiptSjM4mNVu57aoyVHwH+2FUKbuKlmbPlwlcnkr46KTvV'
      'lO1U0m5TZ2SXOpfs1hde+l9wAW7BXY/+zvXqq8X39HV/nQmM5VbhXg2eTHSoL7Md6gTFdpJi'
      'myKS8z7jwDnzC5z5NFv+TTamZ16stEcbD9yCO3Aym6tT7Yf31/AJzvuoH8EPgpcbwDnvGZIu'
      's/KDK+PBffACuOvTOTK/f617ngAvg4cFN7IKdxG8BD5KwQ11qbMB206mh8BHwUsrZ95T2fYX'
      'k+jTsyMhvkPPl3foW4k6HW4iAA8i+FCI+zWccz+9pd4RUulbwCXFBp7lzK+F2z608nfwADxo'
      '+DpScPlag5lKNToOPFXBb5C5/KabEXiyittmx4LbPj0XnnnylVoxuL/ZseB+y9vv7bfZj9fM'
      '40ERvGaC10yEr1mgteCOi16dJdcElS6odHJTcL9FXC+IuMkLYe6JfrNI7oud5oEYMA+9ZvED'
      'dLdypLVGu5uL9HVX7W7ktovrO06Yu+R7129+cDuNJT+6AfNTeZd5fKCJCUzbEOc5zVVWr1L1'
      '8VtkATwPfI8sgt8HfkAegj9yu8zP5JfGewnbboHDlacqnS0zXGuty90N/GYNN+vju82v5Gnj'
      'EwCXMX2Fbddl8IuceWEtPB7B+yP4wL9xt8f8JhueAAXngbPtGR6WrASX4GROgktwsiDBJThZ'
      'lOASXIKTRxJcgpOnEjy11yx5b84VZMsDio2VX7cUG49KjsxbKt1S6TZu7loq3VLpxFoq3VLp'
      'lkq3YbHtNk/sHvOMLNm95nebMH/IfeZ50MQErqZ7lyv9RpF7PlrFl69ZPHLN+mvXjDwOK53z'
      'fsJ5PyNLDtyBk+dunymmm3hKl1fuQrzyQ+L24Dp3HHhD3L2f+dM2MYHZfLXBsOULg3Fz5/gr'
      '4uSvxn+YgA+Dlzbobs3gpQ8yfw+/lgX/D5luHyg3tLf0AAAAAElFTkSuQmCC';

  /// The shared stylesheet. Tokens mirror the app's dark console theme.
  static const String _style = r'''
:root{
  --bg:#0b0e14; --panel:#12161d; --panel-2:#161b23; --line:#252c37;
  --fg:#e6edf3; --muted:#8b949e; --accent:#10b981; --accent-2:#38bdf8;
  --danger:#f43f5e; --radius:14px;
  --mono:ui-monospace,SFMono-Regular,Menlo,Consolas,"Roboto Mono",monospace;
}
*{box-sizing:border-box;margin:0;padding:0}
body{
  min-height:100vh;
  background:
    radial-gradient(900px 480px at 50% -10%, rgba(16,185,129,.11), transparent 70%),
    radial-gradient(700px 400px at 92% 4%, rgba(56,189,248,.07), transparent 68%),
    var(--bg);
  color:var(--fg);
  font:15px/1.55 -apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,Helvetica,Arial,sans-serif;
  padding:24px 16px 56px;
  -webkit-font-smoothing:antialiased;
}
.wrap{max-width:980px;margin:0 auto}
.hs-logo{flex:0 0 auto;display:block}

header.bar{
  display:flex;align-items:center;gap:13px;
  padding-bottom:16px;border-bottom:1px solid var(--line);
  margin-bottom:18px;flex-wrap:wrap
}
header.bar h1{font-size:17px;font-weight:650;letter-spacing:-.2px}
.crumbs{font-size:13px;color:var(--muted);margin-top:3px;word-break:break-all}
.crumbs a{color:var(--accent-2);text-decoration:none}
.crumbs a:hover{text-decoration:underline}
.spacer{flex:1 1 auto}

.chip{
  display:inline-flex;align-items:center;gap:7px;padding:6px 12px;
  border:1px solid var(--line);border-radius:999px;background:var(--panel-2);
  font-size:12.5px;font-weight:600;color:var(--muted);text-decoration:none
}
.chip.ok{color:var(--accent);border-color:rgba(16,185,129,.38);background:rgba(16,185,129,.10)}
.chip.warn{color:#f59e0b;border-color:rgba(245,158,11,.38);background:rgba(245,158,11,.10)}
a.chip:hover{border-color:var(--accent-2);color:var(--accent-2)}
.dot{width:7px;height:7px;border-radius:50%;background:currentColor;flex:0 0 auto}

.tools{display:flex;gap:10px;margin-bottom:14px;flex-wrap:wrap}
input[type=search],input[type=text],input[type=password]{
  background:var(--panel-2);border:1px solid var(--line);color:var(--fg);
  border-radius:10px;padding:11px 13px;font-size:14px;outline:none;width:100%
}
input[type=search]{flex:1;min-width:170px}
input:focus{border-color:var(--accent)}
.count{color:var(--muted);font-size:13px;align-self:center;white-space:nowrap}

table{
  width:100%;border-collapse:collapse;background:var(--panel);
  border:1px solid var(--line);border-radius:12px;overflow:hidden
}
th{
  text-align:left;font-size:11.5px;text-transform:uppercase;letter-spacing:.6px;
  color:var(--muted);background:var(--panel-2);
  border-bottom:1px solid var(--line);white-space:nowrap
}
th a{
  display:block;padding:11px 14px;color:inherit;text-decoration:none;
  display:flex;align-items:center;gap:5px
}
th a:hover{color:var(--fg)}
th .arrow{opacity:.85;font-size:10px}
td{padding:10px 14px;border-bottom:1px solid var(--line);font-size:14px}
tr:last-child td{border-bottom:none}
tr:hover td{background:rgba(255,255,255,.028)}
a.entry{
  color:var(--fg);text-decoration:none;display:flex;align-items:center;
  gap:10px;word-break:break-all
}
a.entry:hover{color:var(--accent)}
.ico{width:19px;text-align:center;flex:0 0 auto;font-size:15px}
.dir{color:var(--accent-2);font-weight:560}
.sz,.dt{color:var(--muted);font-size:13px;white-space:nowrap;font-variant-numeric:tabular-nums}

.up{
  display:inline-flex;align-items:center;gap:8px;margin-bottom:14px;
  padding:9px 14px;background:var(--panel-2);border:1px solid var(--line);
  border-radius:10px;color:var(--accent-2);text-decoration:none;
  font-size:13.5px;font-weight:600
}
.up:hover{border-color:var(--accent-2)}

.card{
  margin-top:18px;padding:18px;background:var(--panel);
  border:1px solid var(--line);border-radius:var(--radius)
}
.card.dashed{border-style:dashed}
.card h2{
  font-size:12px;text-transform:uppercase;letter-spacing:.9px;
  color:var(--muted);margin-bottom:12px;font-weight:700
}
/* The native file control is unstyleable, so it is kept for behaviour and
   accessibility but visually replaced by its own label. */
.filepick{display:flex;align-items:center;gap:12px;flex-wrap:wrap}
.filepick input[type=file]{
  position:absolute;width:1px;height:1px;padding:0;margin:-1px;
  overflow:hidden;clip:rect(0 0 0 0);white-space:nowrap;border:0
}
.filepick label{margin:0;cursor:pointer}
.filepick input[type=file]:focus-visible+label{
  outline:2px solid var(--accent);outline-offset:2px
}
.picked{color:var(--muted);font-size:13px;word-break:break-all}

th.act,td.act{width:1%;white-space:nowrap;text-align:right}
.mini{
  display:inline-flex;align-items:center;gap:6px;padding:6px 11px;
  margin-left:6px;border:1px solid var(--line);border-radius:8px;
  background:var(--panel-2);color:var(--muted);font-size:12.5px;
  font-weight:600;cursor:pointer;font-family:inherit;line-height:1.2
}
/* Drawn inline rather than fetched, so the controls appear with the page and
   survive an offline or heavily filtered client. */
.mini svg{
  width:15px;height:15px;flex:0 0 auto;fill:none;stroke:currentColor;
  stroke-width:1.9;stroke-linecap:round;stroke-linejoin:round;pointer-events:none
}
.mini .lbl{pointer-events:none}
.sr{
  position:absolute;width:1px;height:1px;padding:0;margin:-1px;overflow:hidden;
  clip:rect(0 0 0 0);white-space:nowrap;border:0
}
.mini:hover{color:var(--fg);border-color:var(--accent-2)}
.mini.danger:hover{color:#fda4af;border-color:rgba(244,63,94,.55)}
.mini:disabled{opacity:.5;cursor:progress}

.flash{
  position:fixed;left:50%;bottom:22px;transform:translateX(-50%);
  max-width:min(92vw,520px);padding:12px 16px;border-radius:12px;
  background:var(--panel-2);border:1px solid var(--line);color:var(--fg);
  font-size:13.5px;box-shadow:0 12px 34px rgba(0,0,0,.5);z-index:50
}
.flash.err{border-color:rgba(244,63,94,.5);color:#fda4af}

.btn{
  display:inline-block;margin-top:12px;padding:11px 20px;border:0;
  border-radius:10px;background:linear-gradient(120deg,var(--accent),var(--accent-2));
  color:#04140d;font-size:14px;font-weight:700;cursor:pointer;text-decoration:none
}
.btn:hover{filter:brightness(1.08)}
.btn.ghost{background:transparent;border:1px solid var(--line);color:var(--fg)}
.btn:disabled{opacity:.45;cursor:not-allowed}

.note{
  padding:12px 14px;border-radius:10px;font-size:13px;line-height:1.5;
  border:1px solid var(--line);background:var(--panel-2);color:var(--muted)
}
.note.err{
  border-color:rgba(244,63,94,.42);background:rgba(244,63,94,.10);color:#fda4af
}

.readme{margin-top:20px;padding:20px;background:var(--panel);
  border:1px solid var(--line);border-radius:var(--radius);font-size:14px}
.readme h1,.readme h2,.readme h3{margin:14px 0 8px;line-height:1.3}
.readme h1{font-size:21px}.readme h2{font-size:18px}.readme h3{font-size:15px}
.readme h1:first-child,.readme h2:first-child{margin-top:0}
.readme p{margin:8px 0;color:var(--muted)}
.readme ul{margin:8px 0 8px 20px;color:var(--muted)}
.readme a{color:var(--accent-2)}
.readme code{font-family:var(--mono);font-size:.88em;padding:2px 6px;
  border-radius:5px;background:rgba(255,255,255,.07);color:var(--fg)}
.readme pre{margin:10px 0;padding:13px;border-radius:10px;overflow-x:auto;
  background:var(--bg);border:1px solid var(--line)}
.readme pre code{background:none;padding:0}

code{font-family:var(--mono);font-size:.88em;padding:2px 6px;
  border-radius:5px;background:rgba(255,255,255,.07)}

footer{margin-top:26px;color:var(--muted);font-size:12px;text-align:center}
footer a{color:var(--accent-2);text-decoration:none}
.empty{padding:34px;text-align:center;color:var(--muted);font-size:14px}

.center-page{
  min-height:calc(100vh - 80px);display:flex;align-items:center;
  justify-content:center
}
.panel{
  width:100%;max-width:380px;padding:28px;background:var(--panel);
  border:1px solid var(--line);border-radius:18px;text-align:center
}
.panel .hs-logo{margin:0 auto 16px}
.panel h1{font-size:21px;font-weight:750;letter-spacing:-.4px;margin-bottom:6px}
.panel p.sub{color:var(--muted);font-size:13.5px;margin-bottom:20px}
.field{text-align:left;margin-bottom:12px}
.field label{
  display:block;font-size:11.5px;text-transform:uppercase;letter-spacing:.7px;
  color:var(--muted);font-weight:700;margin-bottom:6px
}
.panel .btn{width:100%;margin-top:6px}
.panel .note{margin-bottom:16px}

@media(max-width:560px){
  .hide-sm{display:none}
  body{padding:16px 11px 44px}
  /* On a phone the row has no width to spare, so the buttons keep the icon
     and drop the word; the accessible name stays on the button itself. */
  .mini .lbl{display:none}
  .mini{padding:7px 9px;margin-left:4px}
}
''';

  static const String _sortScript = r'''
(function(){
  var q=document.getElementById('q');
  var rows=[].slice.call(document.querySelectorAll('tbody tr'));
  var counter=document.getElementById('count');
  if(!q)return;
  q.addEventListener('input',function(){
    var term=(q.value||'').toLowerCase(), shown=0;
    rows.forEach(function(r){
      var hit=r.getAttribute('data-name').toLowerCase().indexOf(term)>-1;
      r.style.display=hit?'':'none';
      if(hit)shown++;
    });
    counter.textContent=shown+' item'+(shown===1?'':'s');
  });
})();
''';

  // -----------------------------------------------------------------------
  // Helpers
  // -----------------------------------------------------------------------

  /// Escapes text destined for an HTML text node or attribute value.
  static String esc(String input) => input
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&#39;');

  static String _fmtSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    const units = ['KB', 'MB', 'GB', 'TB'];
    var size = bytes / 1024;
    var i = 0;
    while (size >= 1024 && i < units.length - 1) {
      size /= 1024;
      i++;
    }
    return '${size.toStringAsFixed(1)} ${units[i]}';
  }

  static String _fmtDate(DateTime t) =>
      '${t.year}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')} '
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  static const _icons = <String, String>{
    'html': '\u{1F310}',
    'htm': '\u{1F310}',
    'css': '\u{1F3A8}',
    'js': '\u{26A1}',
    'mjs': '\u{26A1}',
    'json': '\u{1F4E6}',
    'md': '\u{1F4DD}',
    'txt': '\u{1F4C4}',
    'png': '\u{1F5BC}',
    'jpg': '\u{1F5BC}',
    'jpeg': '\u{1F5BC}',
    'gif': '\u{1F5BC}',
    'webp': '\u{1F5BC}',
    'svg': '\u{1F5BC}',
    'ico': '\u{1F5BC}',
    'mp4': '\u{1F3AC}',
    'webm': '\u{1F3AC}',
    'mkv': '\u{1F3AC}',
    'mp3': '\u{1F3B5}',
    'wav': '\u{1F3B5}',
    'ogg': '\u{1F3B5}',
    'zip': '\u{1F5DC}',
    'tar': '\u{1F5DC}',
    'gz': '\u{1F5DC}',
    'pdf': '\u{1F4D5}',
  };

  static String _iconFor(DirEntryInfo e) {
    if (e.isDir) return '\u{1F4C1}';
    final ext = p.extension(e.name).replaceFirst('.', '').toLowerCase();
    return _icons[ext] ?? '\u{1F4C4}';
  }

  /// Opening boilerplate shared by every rendered page.
  /// Opening boilerplate for a page the server renders itself.
  ///
  /// [nonce] is stamped on every inline block so the response can carry a
  /// Content-Security-Policy that allows this page's own script and nothing
  /// else. Empty renders the page without one, for a caller that is not
  /// setting the header.
  static String _head(
    String title, {
    String accent = '#10b981',
    String accent2 = '#38bdf8',
    String nonce = '',
  }) =>
      '<!DOCTYPE html><html lang="en"><head>'
      '<meta charset="utf-8">'
      '<meta name="viewport" content="width=device-width,initial-scale=1">'
      '<meta name="referrer" content="same-origin">'
      '<title>${esc(title)}</title>'
      '<style${_nonceAttr(nonce)}>$_style</style>'
      // The app's accent overrides the defaults so the browser and the
      // console share one palette.
      '<style${_nonceAttr(nonce)}>'
      ':root{--accent:$accent;--accent-2:$accent2}</style>'
      '</head><body>';

  /// A `nonce` attribute, or nothing when the page is not carrying a policy.
  static String _nonceAttr(String nonce) =>
      nonce.isEmpty ? '' : ' nonce="${esc(nonce)}"';

  static String _footer(String serverName) =>
      '<footer>${esc(serverName)}, an HTTP server running on Android</footer>';

  // -----------------------------------------------------------------------
  // Directory index
  // -----------------------------------------------------------------------

  /// Renders the Apache-style auto-index.
  static String directoryListing({
    required String urlPath,
    required List<DirEntryInfo> entries,
    required String serverName,
    required UploadAccess uploadAccess,
    required bool canUpload,
    required bool canManage,
    required String managePath,
    required String? signedInAs,
    required String? csrfToken,
    required bool showParent,
    required String sortColumn,
    required bool sortDescending,
    required String? readmeHtml,
    required String loginPath,
    required String logoutPath,
    String accent = '#10b981',
    String accent2 = '#38bdf8',
    String nonce = '',
  }) {
    final b = StringBuffer(
      _head(
        'Index of $urlPath',
        accent: accent,
        accent2: accent2,
        nonce: nonce,
      ),
    );
    b.writeln('<div class="wrap">');

    // Breadcrumb trail built from the URL segments.
    final segments = urlPath.split('/').where((s) => s.isNotEmpty).toList();
    final crumbs = StringBuffer('<a href="/">/</a>');
    var acc = '';
    for (final seg in segments) {
      acc += '/${Uri.encodeComponent(seg)}';
      crumbs.write(' <span>&rsaquo;</span> <a href="$acc/">${esc(seg)}</a>');
    }

    b.writeln('<header class="bar">');
    b.writeln(logoSvg(size: 38, id: 'idx', accent: accent, accent2: accent2));
    b.writeln(
      '<div><h1>Index of ${esc(urlPath)}</h1>'
      '<div class="crumbs">$crumbs</div></div>',
    );
    b.writeln('<span class="spacer"></span>');
    b.writeln(
      _accessChip(uploadAccess, canUpload, canManage, signedInAs, logoutPath),
    );
    b.writeln('</header>');

    if (showParent && urlPath != '/') {
      final parent = p.dirname(urlPath.substring(0, urlPath.length - 1));
      final parentUrl = parent == '/' || parent == '.' ? '/' : '$parent/';
      b.writeln(
        '<a class="up" href="${esc(parentUrl)}">&uarr; Parent directory</a>',
      );
    }

    b.writeln('<div class="tools">');
    b.writeln(
      '<input type="search" id="q" placeholder="Filter this folder…" '
      'autocomplete="off">',
    );
    b.writeln(
      '<span class="count" id="count">${entries.length} '
      'item${entries.length == 1 ? '' : 's'}</span>',
    );
    b.writeln('</div>');

    if (entries.isEmpty) {
      b.writeln('<div class="empty">This folder is empty.</div>');
    } else {
      String header(String code, String label, String cssClass) {
        // Clicking the active column flips the direction, as Apache does.
        final active = sortColumn == code;
        final nextOrder = active && !sortDescending ? 'D' : 'A';
        final arrow = active ? (sortDescending ? '▼' : '▲') : '';
        return '<th class="$cssClass"><a href="?C=$code&amp;O=$nextOrder">'
            '$label<span class="arrow">$arrow</span></a></th>';
      }

      b.writeln('<table><thead><tr>');
      b.writeln(header('N', 'Name', ''));
      b.writeln(header('S', 'Size', 'hide-sm'));
      b.writeln(header('M', 'Modified', 'hide-sm'));
      if (canManage) {
        b.writeln('<th class="act"><span class="sr">Actions</span></th>');
      }
      b.writeln('</tr></thead><tbody>');

      for (final e in entries) {
        final href = Uri.encodeComponent(e.name) + (e.isDir ? '/' : '');
        // The manage endpoint takes a decoded path, so the attribute carries
        // the plain name and only HTML-escaping is applied here.
        final fullPath = esc('$urlPath${e.name}');
        b.writeln(
          '<tr data-name="${esc(e.name)}">'
          '<td><a class="entry" href="$href">'
          '<span class="ico">${_iconFor(e)}</span>'
          '<span class="${e.isDir ? 'dir' : ''}">${esc(e.name)}'
          '${e.isDir ? '/' : ''}</span></a></td>'
          '<td class="sz hide-sm">${e.isDir ? '' : _fmtSize(e.size)}</td>'
          '<td class="dt hide-sm">${_fmtDate(e.modified)}</td>'
          '${canManage ? _rowActions(fullPath, e) : ''}'
          '</tr>',
        );
      }
      b.writeln('</tbody></table>');
    }

    b.writeln(
      _uploadSection(
        uploadAccess,
        canUpload,
        canManage,
        signedInAs,
        csrfToken,
        loginPath,
        urlPath,
      ),
    );

    if (readmeHtml != null) {
      b.writeln('<div class="readme">$readmeHtml</div>');
    }

    final scriptTag = '<script${_nonceAttr(nonce)}>';
    b.writeln(_footer(serverName));
    b.writeln('</div>$scriptTag$_sortScript</script>');
    b.writeln('$scriptTag$_filePickScript</script>');
    if (canManage) {
      b.writeln('$scriptTag${_manageScript(managePath, csrfToken)}</script>');
    }
    b.writeln('</body></html>');
    return b.toString();
  }

  /// A pencil and a waste bin, inline so the controls need no icon font,
  /// no extra request and no network at all to show up.
  static const String _iconRename =
      '<svg viewBox="0 0 24 24" aria-hidden="true" focusable="false">'
      '<path d="M4 20.5h4.2L19 9.7a2.4 2.4 0 0 0-3.4-3.4L4.8 17.1z"/>'
      '<path d="M14.3 7.6l2.9 2.9"/></svg>';

  static const String _iconDelete =
      '<svg viewBox="0 0 24 24" aria-hidden="true" focusable="false">'
      '<path d="M4.5 6.8h15"/><path d="M10 10.6v6.6M14 10.6v6.6"/>'
      '<path d="M6.6 6.8 7.5 20h9l.9-13.2"/><path d="M9.4 6.8V3.9h5.2v2.9"/>'
      '</svg>';

  /// Rename and delete buttons for one row of a listing.
  ///
  /// The name is repeated into the accessible name because the label itself is
  /// dropped on a narrow screen, where only the icon is left to identify what
  /// the button would act on.
  static String _rowActions(String escapedPath, DirEntryInfo e) {
    final name = esc(e.name);
    final what = e.isDir ? 'folder' : 'file';
    return '<td class="act">'
        '<button class="mini" type="button" data-act="rename" '
        'data-path="$escapedPath" data-name="$name" '
        'title="Rename $name" aria-label="Rename the $what $name">'
        '$_iconRename<span class="lbl">Rename</span></button>'
        '<button class="mini danger" type="button" data-act="delete" '
        'data-path="$escapedPath" data-name="$name" data-dir="${e.isDir}" '
        'title="Delete $name" aria-label="Delete the $what $name">'
        '$_iconDelete<span class="lbl">Delete</span></button>'
        '</td>';
  }

  /// The permission badge shown in the index header.
  static String _accessChip(
    UploadAccess access,
    bool canUpload,
    bool canManage,
    String? signedInAs,
    String logoutPath,
  ) {
    // Management is the more consequential right, so it is named separately
    // rather than folded into a single vague "full access" label.
    final manage = canManage
        ? ' <span class="chip warn">Rename &amp; delete</span>'
        : '';

    if (signedInAs != null) {
      return '<span class="chip ok"><span class="dot"></span>'
          '${esc(signedInAs)}</span>$manage '
          '<a class="chip" href="${esc(logoutPath)}">Sign out</a>';
    }

    final base = switch (access) {
      UploadAccess.viewOnly => '<span class="chip">Read-only</span>',
      UploadAccess.authenticated =>
        '<span class="chip warn">Sign in to upload</span>',
      UploadAccess.anonymous =>
        canUpload
            ? '<span class="chip ok"><span class="dot"></span>Uploads open</span>'
            : '<span class="chip">Read-only</span>',
    };
    return '$base$manage';
  }

  /// The upload form, a sign-in prompt, or a read-only notice.
  static String _uploadSection(
    UploadAccess access,
    bool canUpload,
    bool canManage,
    String? signedInAs,
    String? csrfToken,
    String loginPath,
    String urlPath,
  ) {
    if (access == UploadAccess.viewOnly) {
      return '<div class="card"><h2>Uploads</h2><div class="note">'
          'This server is published read-only. Files can be browsed and '
          'downloaded, but not added or changed.</div></div>';
    }

    if (!canUpload) {
      // Someone already signed in is not helped by another sign-in
      // button; say what their account actually allows instead.
      if (signedInAs != null) {
        final also = canManage
            ? ' It can rename and delete what is already here.'
            : '';
        return '<div class="card"><h2>Uploads</h2><div class="note">'
            'Signed in as ${esc(signedInAs)}, but this account may not '
            'upload files.$also</div></div>';
      }
      final next = Uri.encodeComponent(urlPath);
      return '<div class="card"><h2>Uploads</h2><div class="note">'
          'Uploading to this server requires an account.</div>'
          '<a class="btn" href="${esc(loginPath)}?next=$next">Sign in</a>'
          '</div>';
    }

    // The CSRF token rides in the action URL so it covers both a plain form
    // post and a scripted upload.
    final action = csrfToken == null
        ? ''
        : '?_csrf=${Uri.encodeComponent(csrfToken)}';

    return '<form class="card dashed" method="post" '
        'enctype="multipart/form-data" action="$action">'
        '<h2>Upload to this folder</h2>'
        '<div class="filepick">'
        '<input type="file" id="fpick" name="file" multiple required>'
        '<label class="btn ghost" for="fpick">Choose files</label>'
        '<span class="picked" id="fpicked">No file chosen</span>'
        '</div>'
        '<div><button class="btn" type="submit">Upload</button></div>'
        '</form>';
  }

  /// Mirrors the chosen files into the styled label beside the picker.
  static const String _filePickScript = r'''
(function(){
  var input=document.getElementById('fpick');
  var out=document.getElementById('fpicked');
  if(!input||!out)return;
  input.addEventListener('change',function(){
    var n=input.files?input.files.length:0;
    out.textContent = n===0 ? 'No file chosen'
      : n===1 ? input.files[0].name
      : n+' files selected';
  });
})();
''';

  /// Wires the per-row rename and delete buttons to the manage endpoint.
  ///
  /// Requests go out as form-encoded POSTs without an HTML Accept header, so
  /// the server answers with JSON and this can report the real reason a call
  /// was refused instead of a generic failure.
  static String _manageScript(String managePath, String? csrfToken) {
    final suffix = csrfToken == null
        ? ''
        : '?_csrf=${Uri.encodeComponent(csrfToken)}';
    return '''
(function(){
  var BASE=${_jsString(managePath)}, SUFFIX=${_jsString(suffix)};

  function flash(text,isError){
    var old=document.querySelector('.flash');
    if(old)old.remove();
    var el=document.createElement('div');
    el.className='flash'+(isError?' err':'');
    el.setAttribute('role','status');
    el.textContent=text;
    document.body.appendChild(el);
    setTimeout(function(){el.remove()},isError?6000:2600);
  }

  function send(route,body,button,done){
    button.disabled=true;
    fetch(BASE+route+SUFFIX,{
      method:'POST',
      headers:{'Content-Type':'application/x-www-form-urlencoded'},
      body:body
    }).then(function(res){
      return res.json().catch(function(){return {};}).then(function(data){
        if(res.ok){done();return;}
        button.disabled=false;
        flash(data.message||('Refused ('+res.status+')'),true);
      });
    }).catch(function(err){
      button.disabled=false;
      flash('Could not reach the server: '+err,true);
    });
  }

  // Walked by hand rather than with closest(): the click can land on the
  // icon inside the button, and closest() is missing from SVG elements on
  // some older WebViews.
  function owner(node){
    while(node&&node.nodeType===1){
      if(node.className&&(' '+node.className+' ').indexOf(' mini ')>-1)return node;
      node=node.parentNode;
    }
    return null;
  }

  document.addEventListener('click',function(ev){
    var b=owner(ev.target);
    if(!b)return;
    var act=b.getAttribute('data-act');
    var path=b.getAttribute('data-path');
    var name=b.getAttribute('data-name');

    if(act==='rename'){
      var next=window.prompt('Rename "'+name+'" to:',name);
      if(next===null)return;
      next=next.trim();
      if(!next||next===name)return;
      send('/rename','path='+encodeURIComponent(path)+
        '&name='+encodeURIComponent(next),b,function(){
          flash('Renamed to '+next);
          location.reload();
        });
      return;
    }

    if(act==='delete'){
      var isDir=b.getAttribute('data-dir')==='true';
      var warn=isDir
        ? 'Delete the folder "'+name+'" and everything inside it?'
        : 'Delete "'+name+'"?';
      if(!window.confirm(warn+'\\n\\nThis cannot be undone.'))return;
      send('/delete','path='+encodeURIComponent(path),b,function(){
        flash('Deleted '+name);
        location.reload();
      });
    }
  });
})();
''';
  }

  /// Encodes a Dart string as a JavaScript string literal.
  static String _jsString(String value) =>
      "'${value.replaceAll(r'\', r'\\').replaceAll("'", r"\'")}'";

  // -----------------------------------------------------------------------
  // Sign-in
  // -----------------------------------------------------------------------

  static String loginPage({
    required String action,
    required String serverName,
    String? error,
    String accent = '#10b981',
    String accent2 = '#38bdf8',
    String nonce = '',
  }) {
    return '''${_head('Sign in to $serverName', accent: accent, accent2: accent2, nonce: nonce)}
<div class="wrap"><div class="center-page"><div class="panel">
${logoSvg(size: 54, id: 'login', accent: accent, accent2: accent2)}
<h1>Sign in</h1>
<p class="sub">An account is needed before you can add or change files here.</p>
${error == null ? '' : '<div class="note err">${esc(error)}</div>'}
<form method="post" action="${esc(action)}" autocomplete="off">
  <div class="field">
    <label for="u">Username</label>
    <input id="u" name="username" type="text" required autofocus
           autocapitalize="none" autocorrect="off" spellcheck="false">
  </div>
  <div class="field">
    <label for="p">Password</label>
    <input id="p" name="password" type="password" required>
  </div>
  <button class="btn" type="submit">Sign in</button>
</form>
</div></div>
${_footer(serverName)}
</div></body></html>''';
  }

  // -----------------------------------------------------------------------
  // Errors
  // -----------------------------------------------------------------------

  static String errorPage({
    required int status,
    required String title,
    required String message,
    required String serverName,
    String accent = '#10b981',
    String accent2 = '#38bdf8',
    String nonce = '',
  }) {
    return '''${_head('$status $title', accent: accent, accent2: accent2, nonce: nonce)}
<style${_nonceAttr(nonce)}>
.code{font-size:74px;font-weight:750;line-height:1;
  background:linear-gradient(135deg,var(--accent),var(--accent-2));
  -webkit-background-clip:text;background-clip:text;color:transparent}
.code-title{margin-top:12px}
</style>
<div class="wrap"><div class="center-page"><div class="panel">
${logoSvg(size: 50, id: 'err', accent: accent, accent2: accent2)}
<div class="code">$status</div>
<h1 class="code-title">${esc(title)}</h1>
<p class="sub">${esc(message)}</p>
<a class="btn ghost" href="/">Back to site root</a>
</div></div>
${_footer(serverName)}
</div></body></html>''';
  }

  /// Attribute stamped on the injected poller.
  ///
  /// A page may be served twice through different paths, or already carry a
  /// copy someone pasted in by hand; this is how the injector recognises its
  /// own work and declines to add a second one.
  static const String liveReloadMarker = 'data-deployee-reload';

  /// The poller injected into served HTML when live reload is enabled.
  ///
  /// Written defensively, because it is spliced into documents this server did
  /// not write: it takes one clearly named global, stays quiet while the tab is
  /// in the background, and gives up rather than hammering a server that has
  /// stopped answering.
  static const String liveReloadSnippet = r'''
<script data-deployee-reload>(function(){
  if(window.__deployeeReload)return;
  window.__deployeeReload=true;
  var token=null,misses=0,timer=null;
  function stop(){if(timer){clearInterval(timer);timer=null;}}
  function poll(){
    if(document.hidden)return;
    fetch('/__deployee/reload',{cache:'no-store'})
      .then(function(r){if(!r.ok)throw 0;return r.text()})
      .then(function(v){
        misses=0;
        if(token===null){token=v;}
        else if(token!==v){stop();location.reload();}
      })
      .catch(function(){if(++misses>20)stop();});
  }
  timer=setInterval(poll,1000); poll();
})();</script>
''';

  /// Reads a user-supplied error page, falling back to the built-in document.
  ///
  /// The path is taken as relative to the published folder and has to stay
  /// there, which is what the setting promises. An absolute path or one that
  /// climbs out is ignored rather than honoured, so a stray value cannot turn
  /// a 404 into a window onto the rest of the device.
  /// Returns the page and whether it is the built-in one.
  ///
  /// The caller needs to know: a page this file wrote can be locked down with
  /// a strict policy, and a page the user brought cannot, because there is no
  /// telling what it needs to load.
  static Future<({String body, bool generated})> resolveErrorBody({
    required String customPath,
    required String documentRoot,
    required int status,
    required String title,
    required String message,
    required String serverName,
    String accent = '#10b981',
    String accent2 = '#38bdf8',
    String nonce = '',
  }) async {
    if (customPath.isNotEmpty) {
      try {
        final root = p.normalize(documentRoot);
        final resolved = p.normalize(p.join(root, customPath));
        if (p.isWithin(root, resolved)) {
          final file = File(resolved);
          if (await file.exists()) {
            return (body: await file.readAsString(), generated: false);
          }
        }
      } catch (_) {
        // Unreadable custom page: fall back to the generated one.
      }
    }
    return (
      body: errorPage(
        status: status,
        title: title,
        message: message,
        serverName: serverName,
        accent: accent,
        accent2: accent2,
        nonce: nonce,
      ),
      generated: true,
    );
  }

  // -----------------------------------------------------------------------
  // README rendering
  // -----------------------------------------------------------------------

  /// Renders the folder README shown beneath a generated index.
  ///
  /// Markdown is escaped first and then given a small, fixed set of inline
  /// rules, so a README can never inject markup into the index page. An
  /// `.html` README keeps its own markup but goes through [sanitizeHtml]
  /// first.
  static String renderReadme(String raw, {bool isHtml = false}) {
    if (isHtml) return sanitizeHtml(raw);

    final out = StringBuffer();
    final lines = esc(raw).split('\n');
    var inList = false;
    var inCode = false;

    void closeList() {
      if (inList) {
        out.writeln('</ul>');
        inList = false;
      }
    }

    for (final line in lines) {
      if (line.trimLeft().startsWith('```')) {
        closeList();
        out.writeln(inCode ? '</code></pre>' : '<pre><code>');
        inCode = !inCode;
        continue;
      }
      if (inCode) {
        out.writeln(line);
        continue;
      }

      final heading = RegExp(r'^(#{1,3})\s+(.*)$').firstMatch(line);
      if (heading != null) {
        closeList();
        final level = heading.group(1)!.length;
        out.writeln('<h$level>${_inline(heading.group(2)!)}</h$level>');
        continue;
      }

      final bullet = RegExp(r'^\s*[-*+]\s+(.*)$').firstMatch(line);
      if (bullet != null) {
        if (!inList) {
          out.writeln('<ul>');
          inList = true;
        }
        out.writeln('<li>${_inline(bullet.group(1)!)}</li>');
        continue;
      }

      closeList();
      if (line.trim().isEmpty) continue;
      out.writeln('<p>${_inline(line)}</p>');
    }

    closeList();
    if (inCode) out.writeln('</code></pre>');
    return out.toString();
  }

  /// Tags an HTML README may keep. Everything else becomes text.
  static const Set<String> _allowedTags = {
    'a',
    'b',
    'blockquote',
    'br',
    'code',
    'dd',
    'div',
    'dl',
    'dt',
    'em',
    'h1',
    'h2',
    'h3',
    'h4',
    'h5',
    'h6',
    'hr',
    'i',
    'li',
    'ol',
    'p',
    'pre',
    's',
    'small',
    'span',
    'strong',
    'sub',
    'sup',
    'table',
    'tbody',
    'td',
    'tfoot',
    'th',
    'thead',
    'tr',
    'u',
    'ul',
  };

  /// Attributes that survive, per tag. Nothing here can execute.
  static const Map<String, Set<String>> _allowedAttributes = {
    'a': {'href', 'title'},
    'td': {'colspan', 'rowspan'},
    'th': {'colspan', 'rowspan', 'scope'},
    'ol': {'start'},
  };

  /// Only `<` immediately followed by a letter opens a tag, which is what a
  /// browser does too; `a < b` in prose stays prose. Whitespace is tolerated
  /// after `</` because a browser swallows that construct either way.
  static final RegExp _tagPattern = RegExp(
    r'<(/\s*)?([A-Za-z][A-Za-z0-9]*)((?:[^>"'
    "'"
    r']|"[^"]*"|'
    "'[^']*'"
    r')*)/?>',
  );

  /// Comments, doctypes and processing instructions, dropped whole.
  static final RegExp _notMarkupPattern = RegExp(
    r'<!--.*?-->|<![^>]*>|<\?[^>]*>',
    dotAll: true,
  );

  static final RegExp _attrPattern = RegExp(
    '([A-Za-z_:][-A-Za-z0-9_:.]*)\\s*=\\s*'
    '(?:"([^"]*)"|\'([^\']*)\'|([^\\s"\'>=`]+))',
  );

  /// Strips everything executable out of author-supplied HTML.
  ///
  /// An `.html` README used to be inserted into the generated index verbatim,
  /// which is what Apache's ReadmeName does. On a server that accepts uploads
  /// that is a way in: anyone able to write the file could put a script on a
  /// page this server generates, and that page carries the request token the
  /// rename and delete controls use.
  ///
  /// The approach is an allowlist, not a blocklist. Only known tags survive,
  /// and only with known attributes whose values are re-escaped on the way
  /// out, so nothing an author writes reaches the page as markup unless it is
  /// on the list. Anything else, `<script>` and `<style>` and their contents
  /// included, is dropped or shown as the text it is.
  static String sanitizeHtml(String raw) {
    // Comments first: what is left cannot contain a `>` that belongs to one.
    final document = raw.replaceAll(_notMarkupPattern, '');

    final out = StringBuffer();
    var cursor = 0;
    // Tags whose *contents* go too, not just the tag itself.
    var skipUntil = '';

    for (final match in _tagPattern.allMatches(document)) {
      final closing = match.group(1) != null;
      final name = match.group(2)!.toLowerCase();

      if (skipUntil.isNotEmpty) {
        if (closing && name == skipUntil) {
          skipUntil = '';
          cursor = match.end;
        }
        continue;
      }

      out.write(esc(document.substring(cursor, match.start)));
      cursor = match.end;

      if (name == 'script' || name == 'style' || name == 'template') {
        if (!closing) skipUntil = name;
        continue;
      }
      if (!_allowedTags.contains(name)) continue;

      if (closing) {
        out.write('</$name>');
        continue;
      }
      out
        ..write('<')
        ..write(name)
        ..write(_safeAttributes(name, match.group(3) ?? ''))
        ..write('>');
    }

    out.write(esc(document.substring(cursor)));
    return out.toString();
  }

  /// Re-emits only the attributes [tag] is allowed, with escaped values.
  static String _safeAttributes(String tag, String raw) {
    final allowed = _allowedAttributes[tag];
    if (allowed == null || allowed.isEmpty) return '';

    final out = StringBuffer();
    for (final match in _attrPattern.allMatches(raw)) {
      final name = match.group(1)!.toLowerCase();
      if (!allowed.contains(name)) continue;

      final value = match.group(2) ?? match.group(3) ?? match.group(4) ?? '';
      if (name == 'href') {
        final target = _safeLink(value);
        if (target == null) continue;
        out.write(' href="${esc(target)}" rel="noopener noreferrer"');
        continue;
      }
      out.write(' $name="${esc(value)}"');
    }
    return out.toString();
  }

  /// The only schemes an anchor may carry.
  static const Set<String> _linkSchemes = {'http', 'https', 'mailto'};

  static final RegExp _schemePattern = RegExp(r'^[a-z][a-z0-9+.-]*$');

  /// Link targets limited to plain web addresses and same-site paths, so no
  /// `javascript:` or `data:` URL can ride in on an anchor.
  ///
  /// Tabs and line breaks are removed first. A browser strips them out of a
  /// URL before it decides what scheme the URL has, which is why
  /// `jav&#9;ascript:alert(1)` runs: written literally it does not look like
  /// `javascript:` to anything reading the string, and it does to the browser.
  /// Stripping them here means the scheme checked below is the scheme the
  /// browser will act on.
  static String? _safeLink(String value) {
    final target = value.replaceAll(RegExp(r'[\u0009\u000A\u000D]'), '').trim();
    if (target.isEmpty) return null;
    // Nothing else non-printing has any business in a link.
    if (target.codeUnits.any((c) => c < 0x20 || c == 0x7f)) return null;
    if (target.startsWith('#') || target.startsWith('/')) return target;

    // A scheme is everything before the first colon, when that reads as one.
    // Anything else, `./notes:2024` included, is a relative path.
    final colon = target.indexOf(':');
    if (colon > 0) {
      final scheme = target.substring(0, colon).toLowerCase();
      if (_schemePattern.hasMatch(scheme)) {
        return _linkSchemes.contains(scheme) ? target : null;
      }
    }
    return target;
  }

  /// Inline markdown: code spans, bold, italic and links.
  static String _inline(String text) {
    var result = text.replaceAllMapped(
      RegExp(r'`([^`]+)`'),
      (m) => '<code>${m.group(1)}</code>',
    );
    result = result.replaceAllMapped(
      RegExp(r'\*\*([^*]+)\*\*'),
      (m) => '<strong>${m.group(1)}</strong>',
    );
    result = result.replaceAllMapped(
      RegExp(r'(?<!\*)\*([^*\n]+)\*(?!\*)'),
      (m) => '<em>${m.group(1)}</em>',
    );
    // Only http(s) and root-relative targets become links.
    result = result.replaceAllMapped(
      RegExp(
        r'\[([^\]]+)\]\((https?:&#47;&#47;[^)\s]+|https?://[^)\s]+|/[^)\s]*)\)',
      ),
      (m) =>
          '<a href="${m.group(2)}" rel="noopener noreferrer">'
          '${m.group(1)}</a>',
    );
    return result;
  }

  // -----------------------------------------------------------------------
  // Starter site
  // -----------------------------------------------------------------------

  /// Version of [starterIndexHtml]. Bumped whenever the page changes so a
  /// site still carrying an untouched copy can be brought up to date; see
  /// `FsService.refreshStarterIfPristine`.
  static const int starterVersion = 3;

  /// The default page written into a new site.
  ///
  /// One file, with no stylesheet, script, font or image beside it, so
  /// emptying or rearranging the published folder cannot leave it
  /// half-rendered. What it says about who may write files is not baked in
  /// either: it reads the live setting from `/__deployee/status` and redraws,
  /// so changing the mode in the app shows up in an open browser without this
  /// file being rewritten. Served by another server, or by none at all, it
  /// degrades to plain static text rather than breaking.
  static String starterIndexHtml() => r'''<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="color-scheme" content="dark">
<meta name="generator" content="DePloyee starter 3">
<meta name="description" content="Default page for DePloyee, a web server running on this device">
<title>DePloyee</title>
<style>
:root{
  --bg:#0b0e14; --panel:#12161d; --panel-2:#161b23; --line:#252c37;
  --fg:#e6edf3; --muted:#8b949e; --accent:#10b981; --accent-2:#38bdf8;
  --warn:#f59e0b; --radius:14px;
  --mono:ui-monospace,SFMono-Regular,Menlo,Consolas,"Roboto Mono",monospace;
}
*{box-sizing:border-box;margin:0;padding:0}
html{-webkit-text-size-adjust:100%}
body{
  min-height:100vh;
  background:
    radial-gradient(900px 460px at 50% -12%, rgba(56,189,248,.10), transparent 70%),
    var(--bg);
  color:var(--fg);
  font:15px/1.6 -apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,Helvetica,Arial,sans-serif;
  padding:28px 16px 64px;
  -webkit-font-smoothing:antialiased;
}
.page{max-width:740px;margin:0 auto;display:flex;flex-direction:column;gap:30px}

.top{display:flex;align-items:center;gap:15px}
.top svg{flex:0 0 auto;display:block}
h1{font-size:26px;font-weight:800;letter-spacing:-.7px;line-height:1.1}
.grad{
  background:linear-gradient(120deg,var(--accent),var(--accent-2));
  -webkit-background-clip:text;background-clip:text;color:transparent
}
.status{display:flex;align-items:center;gap:8px;margin-top:3px;color:var(--muted);font-size:13.5px}
.dot{
  width:8px;height:8px;border-radius:50%;background:var(--accent);flex:0 0 auto;
  box-shadow:0 0 0 3px rgba(16,185,129,.16)
}

h2{font-size:19px;font-weight:700;letter-spacing:-.3px;margin-bottom:8px}
h3{
  display:flex;align-items:center;gap:9px;
  font-size:11.5px;text-transform:uppercase;letter-spacing:.9px;
  color:var(--muted);font-weight:700;margin-bottom:11px
}
p+p{margin-top:9px}
.muted{color:var(--muted);font-size:14px}
b{font-weight:650;color:var(--fg)}
a{color:var(--accent-2)}

.card{padding:20px;background:var(--panel);border:1px solid var(--line);border-radius:var(--radius)}

.tag{
  font-size:9.5px;letter-spacing:.8px;padding:3px 7px;border-radius:999px;
  border:1px solid var(--line);color:var(--muted);background:var(--panel-2);font-weight:700
}
.tag.on{color:var(--accent);border-color:rgba(16,185,129,.4)}

.chipline{display:flex;flex-wrap:wrap;gap:8px;margin-bottom:12px}
.chip{
  display:inline-flex;align-items:center;gap:7px;padding:6px 13px;border-radius:999px;
  border:1px solid var(--line);background:var(--panel-2);
  font-size:12.5px;font-weight:650;color:var(--muted)
}
.chip.ok{color:var(--accent);border-color:rgba(16,185,129,.38);background:rgba(16,185,129,.10)}
.chip.warn{color:var(--warn);border-color:rgba(245,158,11,.38);background:rgba(245,158,11,.10)}

.facts{
  display:grid;grid-template-columns:repeat(auto-fit,minmax(215px,1fr));
  gap:1px;background:var(--line);border:1px solid var(--line);
  border-radius:12px;overflow:hidden
}
.facts>div{
  display:flex;align-items:baseline;justify-content:space-between;gap:12px;
  padding:12px 14px;background:var(--panel)
}
dt{color:var(--muted);font-size:12.5px}
dd{font-family:var(--mono);font-size:13px;text-align:right;word-break:break-all}

.btn{
  display:inline-block;margin:12px 8px 0 0;padding:11px 20px;border:0;border-radius:10px;
  font:inherit;font-size:14px;font-weight:700;cursor:pointer;text-decoration:none;
  background:linear-gradient(120deg,var(--accent),var(--accent-2));color:#04140d
}
.btn:hover{filter:brightness(1.08)}
.btn.ghost{background:transparent;border:1px solid var(--line);color:var(--fg)}
.btn.ghost:hover{border-color:var(--accent-2);color:var(--accent-2)}
.btn:disabled{opacity:.5;cursor:progress}

.files{
  list-style:none;border:1px solid var(--line);border-radius:12px;overflow:hidden;
  background:var(--line);display:grid;gap:1px
}
.files li{background:var(--panel)}
.files a{
  display:flex;align-items:center;gap:11px;padding:11px 14px;
  color:var(--fg);text-decoration:none;font-size:14px
}
.files a:hover{background:var(--panel-2);color:var(--accent)}
.files .ico{width:18px;text-align:center;flex:0 0 auto;font-size:14px}
.files .nm{flex:1 1 auto;word-break:break-all}
.files .dir .nm{color:var(--accent-2);font-weight:600}
.files .meta{color:var(--muted);font-size:12.5px;font-family:var(--mono);white-space:nowrap}

.caps{
  list-style:none;display:grid;gap:1px;background:var(--line);
  border:1px solid var(--line);border-radius:12px;overflow:hidden
}
.caps li{
  display:flex;align-items:baseline;gap:10px;padding:12px 14px;
  background:var(--panel);font-size:13.5px;color:var(--muted)
}
.caps .txt{flex:1 1 auto}
.caps b{display:block;margin-bottom:2px;font-size:14px}
.caps .state{
  font-family:var(--mono);font-size:11px;color:var(--muted);
  white-space:nowrap;opacity:.75
}
.caps .state.on{color:var(--accent);opacity:1}

.note{
  padding:13px 15px;border-radius:11px;font-size:13.5px;line-height:1.55;
  border:1px solid var(--line);background:var(--panel-2);color:var(--muted)
}
.fineprint{margin-top:14px;color:var(--muted);font-size:12.5px;line-height:1.55}

code{font-family:var(--mono);font-size:.88em;padding:2px 6px;border-radius:5px;background:rgba(255,255,255,.07)}

footer{padding-top:22px;border-top:1px solid var(--line);color:var(--muted);font-size:12.5px;text-align:center}

[hidden]{display:none !important}

@media(min-width:640px){.caps{grid-template-columns:1fr 1fr}}
@media(max-width:480px){body{padding:20px 13px 48px}h1{font-size:23px}}
</style>
</head>
<body>
<main class="page">

  <header class="top">
    <svg width="52" height="52" viewBox="0 0 100 100" role="img" aria-label="DePloyee">
      <defs>
        <linearGradient id="hsg" gradientUnits="userSpaceOnUse" x1="8" y1="5" x2="92" y2="97">
          <stop offset="0" stop-color="#10b981" id="hsg1"/>
          <stop offset="1" stop-color="#38bdf8" id="hsg2"/>
        </linearGradient>
        <mask id="hsm">
          <rect width="100" height="100" fill="black"/>
          <rect x="16" y="62" width="68" height="15" rx="6" fill="white"/>
          <rect x="16" y="82" width="68" height="15" rx="6" fill="white"/>
          <circle cx="27" cy="69.5" r="3.6" fill="black"/>
          <circle cx="27" cy="89.5" r="3.6" fill="black"/>
        </mask>
      </defs>
      <g fill="none" stroke="url(#hsg)" stroke-width="9" stroke-linecap="round">
        <path d="M12.686 30.684 A44 44 0 0 1 87.314 30.684"/>
        <path d="M27.103 39.692 A27 27 0 0 1 72.897 39.692"/>
      </g>
      <rect width="100" height="100" fill="url(#hsg)" mask="url(#hsm)"/>
    </svg>
    <div>
      <h1>Http<span class="grad">Serve</span></h1>
      <p class="status"><span class="dot"></span><span id="f-tagline">Serving from this device</span></p>
    </div>
  </header>

  <section class="card">
    <h2>It works</h2>
    <p>The server is up and answering requests. This is the placeholder page it was set up with, and replacing it is the first thing to do.</p>
    <p class="muted">
      What you are reading is <code>index.html</code> in the published folder. Open the
      <b>Files</b> tab in the app, edit it, save, then refresh here. Everything this page
      needs is inside that one file, so the rest of the folder can be emptied or
      rearranged without leaving it half-rendered.
    </p>
  </section>

  <section>
    <h3>Connection</h3>
    <dl class="facts">
      <div><dt>Address</dt><dd id="f-host">unknown</dd></div>
      <div><dt>Protocol</dt><dd id="f-proto">unknown</dd></div>
      <div><dt>Loaded</dt><dd id="f-time">unknown</dd></div>
      <div><dt>Round trip</dt><dd id="f-ping">not measured</dd></div>
    </dl>
    <button class="btn ghost" id="ping" type="button">Measure round trip</button>
  </section>

  <section>
    <h3>Who may change files <span class="tag" id="share-tag">checking</span></h3>
    <div class="card">
      <div class="chipline">
        <span class="chip" id="share-chip">Checking the server</span>
        <span class="chip warn" id="manage-chip" hidden>Rename &amp; delete</span>
      </div>
      <p id="share-text">
        The server itself holds this setting. Asking it now.
      </p>
      <p class="muted" id="share-you" hidden></p>
      <p id="share-actions"></p>
      <p class="fineprint">
        The setting lives in the app under <b>Server &rsaquo; File sharing</b>. It covers
        whether visitors may upload at all, whether they have to sign in first, and
        whether they may rename and delete what is already here. This page follows it
        as you change it, without the file being rewritten.
      </p>
    </div>
  </section>

  <section>
    <h3>What is published</h3>
    <p class="muted" style="margin-bottom:12px">
      One folder is served as <code>/</code>. Everything inside it is reachable;
      nothing outside it can be requested.
    </p>
    <div id="tree"><p class="note">Reading the published folder.</p></div>
  </section>

  <section>
    <h3>What this server does</h3>
    <ul class="caps" id="caps">
      <li data-cap="directoryListing"><span class="txt"><b>Directory indexes</b>sortable listings, IndexIgnore, README</span><span class="state"></span></li>
      <li data-cap="ranges"><span class="txt"><b>Range requests</b>seekable audio and video</span><span class="state"></span></li>
      <li data-cap="gzip"><span class="txt"><b>gzip</b>text, CSS, JS, JSON and SVG above a size threshold</span><span class="state"></span></li>
      <li data-cap="etag"><span class="txt"><b>ETag caching</b>conditional requests answered 304</span><span class="state"></span></li>
      <li data-cap="accounts"><span class="txt"><b>Accounts</b>PBKDF2 passwords, signed sessions, rate limiting</span><span class="state"></span></li>
      <li data-cap="liveReload"><span class="txt"><b>Live reload</b>open browsers refresh when a file is saved</span><span class="state"></span></li>
      <li data-cap="cors"><span class="txt"><b>CORS and headers</b>cross-origin rules and custom response headers</span><span class="state"></span></li>
      <li data-cap="adminApi"><span class="txt"><b>Admin API</b>token-guarded JSON for remote file management</span><span class="state"></span></li>
    </ul>
  </section>

  <footer>Served by <b>DePloyee</b>, a web server running on this device</footer>

</main>

<script>
(function () {
  "use strict";

  var STATUS = "/__deployee/status";
  var POLL_MS = 5000;

  function el(id) { return document.getElementById(id); }
  function put(id, value) { var n = el(id); if (n) { n.textContent = value; } }
  function show(node, on) { if (node) { node.hidden = !on; } }

  var now = (window.performance && window.performance.now)
    ? function () { return window.performance.now(); }
    : function () { return Date.now(); };

  // ---- connection --------------------------------------------------------

  put("f-host", location.host || "this device");
  put("f-proto", (location.protocol || "").replace(":", "").toUpperCase() || "unknown");
  put("f-time", new Date().toLocaleString());

  var pingButton = el("ping");
  if (pingButton) {
    pingButton.addEventListener("click", function () {
      put("f-ping", "measuring…");
      pingButton.disabled = true;
      var started = now();
      var done = function (value) {
        put("f-ping", value);
        pingButton.disabled = false;
      };
      fetch(location.href, { method: "HEAD", cache: "no-store" })
        .then(function () { done(Math.round(now() - started) + " ms"); })
        .catch(function () { done("unreachable"); });
    });
  }

  // ---- small helpers -----------------------------------------------------

  function element(tag, className, textValue) {
    var node = document.createElement(tag);
    if (className) { node.className = className; }
    if (textValue !== undefined) { node.textContent = textValue; }
    return node;
  }

  function button(href, label, className) {
    var a = element("a", className, label);
    a.setAttribute("href", href);
    return a;
  }

  function size(bytes) {
    if (typeof bytes !== "number" || bytes < 0) { return ""; }
    if (bytes < 1024) { return bytes + " B"; }
    var units = ["KB", "MB", "GB", "TB"];
    var value = bytes / 1024;
    var i = 0;
    while (value >= 1024 && i < units.length - 1) { value /= 1024; i += 1; }
    return value.toFixed(1) + " " + units[i];
  }

  // ---- who may change files ---------------------------------------------

  var UNKNOWN_TEXT = "This server did not say who may change files here. Open "
    + "Server › File sharing in the app to see the setting.";

  var MODES = {
    viewOnly: {
      chip: "Read only",
      tone: "chip",
      text: "This server is published read-only. Visitors may browse and download; "
          + "uploads, renames and deletes are all refused before a request body is read."
    },
    authenticated: {
      chip: "Sign-in required",
      tone: "chip warn",
      text: "Only accounts created in the app may change files here, and only after "
          + "signing in. Each account carries its own rights."
    },
    anonymous: {
      chip: "Open to anyone",
      tone: "chip warn",
      text: "Anyone who can reach this address may write files into the published "
          + "folder, with no sign-in at all."
    }
  };

  function renderSharing(sharing, uploadsExists) {
    // An answer that names no mode is reported as unknown rather than guessed
    // at: claiming "read only" to somebody whose server is wide open would be
    // the worst thing this page could get wrong.
    var mode = MODES[sharing.mode] || null;

    var chip = el("share-chip");
    if (chip) {
      chip.textContent = mode ? mode.chip : "Unknown";
      chip.className = mode ? mode.tone : "chip";
    }
    show(el("manage-chip"), mode !== null && sharing.manageGranted === true);
    put("share-text", mode ? mode.text : UNKNOWN_TEXT);

    var you = el("share-you");
    if (you && mode) {
      var lines = [];
      if (sharing.signedInAs) { lines.push("Signed in as " + sharing.signedInAs + "."); }
      if (sharing.canUpload && sharing.canManage) {
        lines.push("From this browser you may upload files, and rename or delete them.");
      } else if (sharing.canUpload) {
        lines.push("From this browser you may upload files.");
      } else if (sharing.canManage) {
        lines.push("From this browser you may rename and delete files, but not upload.");
      } else {
        lines.push("From this browser you have read-only access.");
      }
      you.textContent = lines.join(" ");
      show(you, true);
    } else {
      show(you, false);
    }

    var actions = el("share-actions");
    if (actions) {
      actions.textContent = "";
      if (sharing.signedInAs) {
        actions.appendChild(button(sharing.logoutPath || "/", "Sign out", "btn ghost"));
      } else if (sharing.mode === "authenticated" && sharing.loginPath) {
        actions.appendChild(button(
          sharing.loginPath + "?next=" + encodeURIComponent(location.pathname || "/"),
          "Sign in",
          "btn"
        ));
      }
      if (uploadsExists) {
        actions.appendChild(button("/uploads/", "Open the uploads folder", "btn ghost"));
      }
    }

    var tag = el("share-tag");
    if (tag) {
      tag.textContent = mode ? "live" : "unknown";
      tag.className = mode ? "tag on" : "tag";
    }
  }

  // ---- the published folder ----------------------------------------------

  function renderTree(root) {
    var box = el("tree");
    if (!box) { return false; }
    box.textContent = "";

    if (!root || root.listable !== true) {
      box.appendChild(element(
        "p",
        "note",
        "Directory listing is switched off, so the contents of the published folder "
          + "are not shown here. Files inside it are still served."
      ));
      return false;
    }

    var entries = (root.entries && root.entries.length) ? root.entries : [];
    if (!entries.length) {
      box.appendChild(element("p", "note", "The published folder is empty."));
      return false;
    }

    var list = element("ul", "files");
    var hasUploads = false;

    entries.forEach(function (entry) {
      var name = String(entry.name === undefined ? "" : entry.name);
      if (!name) { return; }
      var isDir = entry.dir === true;
      if (isDir && name.toLowerCase() === "uploads") { hasUploads = true; }

      var row = document.createElement("li");
      var link = element("a", isDir ? "dir" : "");
      link.setAttribute("href", "/" + encodeURIComponent(name) + (isDir ? "/" : ""));
      link.appendChild(element("span", "ico", isDir ? "\u{1F4C1}" : "\u{1F4C4}"));
      link.appendChild(element("span", "nm", name + (isDir ? "/" : "")));
      link.appendChild(element("span", "meta", isDir ? "folder" : size(entry.size)));

      row.appendChild(link);
      list.appendChild(row);
    });

    box.appendChild(list);
    box.setAttribute("data-rendered", "1");
    if (root.truncated === true) {
      box.appendChild(element(
        "p",
        "fineprint",
        "Only the first " + entries.length + " entries are shown here."
      ));
    }
    return hasUploads;
  }

  // ---- what this server does ---------------------------------------------

  function renderCaps(features) {
    var nodes = document.querySelectorAll("#caps li");
    Array.prototype.forEach.call(nodes, function (node) {
      var key = node.getAttribute("data-cap");
      var state = node.querySelector(".state");
      if (!state) { return; }
      var value = features ? features[key] : undefined;

      if (key === "accounts") {
        var count = typeof value === "number" ? value : 0;
        state.textContent = count === 0
          ? "none"
          : count + (count === 1 ? " account" : " accounts");
        state.className = count > 0 ? "state on" : "state";
        return;
      }
      state.textContent = value === true ? "on" : "off";
      state.className = value === true ? "state on" : "state";
    });
  }

  // ---- theme -------------------------------------------------------------

  function applyTheme(theme) {
    if (!theme) { return; }
    var root = document.documentElement;
    if (theme.accent) {
      root.style.setProperty("--accent", theme.accent);
      var stop1 = el("hsg1");
      if (stop1) { stop1.setAttribute("stop-color", theme.accent); }
    }
    if (theme.accent2) {
      root.style.setProperty("--accent-2", theme.accent2);
      var stop2 = el("hsg2");
      if (stop2) { stop2.setAttribute("stop-color", theme.accent2); }
    }
  }

  // ---- polling -----------------------------------------------------------

  var lastSignature = null;
  var reportedOffline = false;

  function apply(status) {
    reportedOffline = false;

    var signature = JSON.stringify(status);
    if (signature === lastSignature) { return; }
    lastSignature = signature;

    applyTheme(status.theme);
    if (status.server) {
      put("f-tagline", "Served by " + status.server + " on this device");
    }
    renderSharing(status.sharing || {}, renderTree(status.root));
    renderCaps(status.features);
  }

  function offline() {
    if (reportedOffline) { return; }
    reportedOffline = true;
    lastSignature = null;

    var tag = el("share-tag");
    if (tag) { tag.textContent = "offline"; tag.className = "tag"; }

    var chip = el("share-chip");
    if (chip) { chip.textContent = "Unknown"; chip.className = "chip"; }
    show(el("manage-chip"), false);
    show(el("share-you"), false);

    put(
      "share-text",
      "This page could not reach the DePloyee status endpoint, so it cannot show the "
        + "current setting here. Open Server › File sharing in the app to see it."
    );

    // A listing that already drew stays; only the opening placeholder, which
    // would otherwise sit there saying it is still reading, is replaced.
    var box = el("tree");
    if (box && box.getAttribute("data-rendered") !== "1") {
      box.textContent = "";
      box.appendChild(element(
        "p",
        "note",
        "The published folder could not be read from here."
      ));
    }
  }

  function refresh() {
    fetch(STATUS, { cache: "no-store", credentials: "same-origin" })
      .then(function (response) {
        if (!response.ok) { throw new Error("status " + response.status); }
        return response.json();
      })
      .then(function (data) {
        if (data && typeof data === "object") { apply(data); } else { offline(); }
      })
      .catch(offline);
  }

  refresh();
  setInterval(function () { if (!document.hidden) { refresh(); } }, POLL_MS);
  document.addEventListener("visibilitychange", function () {
    if (!document.hidden) { refresh(); }
  });
})();
</script>
</body>
</html>
''';
}
