// Buluvo — Native WebView kabuğu (TAM sürüm).
// Tam ekran WebView (adres çubuğu yok) + native splash + geri tuşu + foto yükleme
// + dış link + native Google Play Billing köprüsü
// + k83: bağlantı yok ekranı, tema → durum çubuğu, yakınlaştırma kapalı.
// + 1005: web sayfasının konum (GPS) isteği → Android konum izni.
// + 1008: cihazdaki Google hesabıyla giriş (native hesap seçici); başarısızsa web akışı.
// + 1013: Google giriş hatasi sunucuya bildirilir; web akisina duserken login_hint tasinir.
// + 1012: bildirimler sesli + titreşimli (yeni kanal blv_bildirim_v2, Importance.max).
// + 1011: uygulama ön plandayken de bildirim görünür (onMessage -> yerel bildirim).
// + 1010: Firebase Cloud Messaging — uygulama tamamen kapalıyken de beğeni /
//         eşleşme / mesaj bildirimi düşer. Cihaz token'ı WebView içinden
//         /_uye/fcm-kayit'e gönderilir (oturum çerezi orada).
// + 1009: mobil bildirimler. (a) Beğeni / profil ziyareti / eşleşme / yeni mesaj:
//         uygulama açıkken veya arka planda canlıyken sunucu yoklanır ve Android
//         bildirimi gösterilir. (b) Akşam 19:00-23:00 arasında rastgele saatte
//         "bölgende çok kişi çevrimiçi" bildirimi — AlarmManager ile zamanlandığı
//         için uygulama tamamen kapalıyken de düşer. FCM/Firebase gerekmez.
// + 1007: gerçek sistem çubuğu boşlukları → CSS (--blv-ust/--blv-alt), klavye
//         anında açılır (adjustResize).
//
// Ödeme köprüsü: katman (BuluvoApp UA'sını tanıyınca) "Google Play ile öde"
//   butonunu window.BLVNative.postMessage(JSON{sku}) çağırır. Flutter native
//   satın almayı yapar, jetonu web'e verir (window.blvPlayDogrula), web
//   /_odeme/play/dogrula'ya (çerezle) gönderir, başarı ekranını gösterir.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:image_picker/image_picker.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'dart:math';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

const String kSite = 'https://buluvo.com';
const String kUa =
    'Mozilla/5.0 (Linux; Android 13; Buluvo) AppleWebKit/537.36 (KHTML, like Gecko) '
    'Chrome/122.0.0.0 Mobile Safari/537.36 BuluvoApp/2.0';

/* ===================== 1010: FCM ===================== */
// Arka plan/kapalı durumda gelen bildirimleri Android kendisi gösterir;
// bu kanca yalnız veri mesajları için gerekir, boş kalması yeterli.
@pragma('vm:entry-point')
Future<void> fcmArkaPlan(RemoteMessage mesaj) async {}

Future<void> fcmKur() async {
  try {
    await Firebase.initializeApp();
    FirebaseMessaging.onBackgroundMessage(fcmArkaPlan);
    await FirebaseMessaging.instance.requestPermission();
    // 1011: uygulama açıkken Android bildirimi kendisi göstermez — biz gösteriyoruz
    FirebaseMessaging.onMessage.listen((RemoteMessage m) {
      try {
        final b = m.notification?.title ?? (m.data['baslik']?.toString() ?? '');
        final g = m.notification?.body ?? (m.data['metin']?.toString() ?? '');
        if (b.isEmpty && g.isEmpty) return;
        bldGoster(2200 + (m.messageId?.hashCode ?? 0).abs() % 500, b.isEmpty ? 'Buluvo' : b, g);
      } catch (_) {}
    });
  } catch (_) {}
}

Future<String?> fcmToken() async {
  try { return await FirebaseMessaging.instance.getToken(); } catch (_) { return null; }
}

/* ===================== 1009: BİLDİRİMLER ===================== */
const String kBldKanal = 'blv_bildirim_v2';
const String kBldKanalAksam = 'blv_aksam';
final FlutterLocalNotificationsPlugin kBld = FlutterLocalNotificationsPlugin();
bool _bldHazir = false;

Future<void> bldKur() async {
  if (_bldHazir) return;
  try {
    tzdata.initializeTimeZones();
    tz.setLocalLocation(tz.getLocation('Europe/Istanbul'));
    await kBld.initialize(const InitializationSettings(
      android: AndroidInitializationSettings('@mipmap/ic_launcher'),
    ));
    final and = kBld.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    await and?.createNotificationChannel(const AndroidNotificationChannel(
      kBldKanal, 'Beğeni, eşleşme ve mesaj',
      description: 'Biri seni beğendi, profiline baktı, eşleştiniz, mesaj geldi',
      importance: Importance.max,
      playSound: true,
      enableVibration: true,
      enableLights: true,
    ));
    await and?.createNotificationChannel(const AndroidNotificationChannel(
      kBldKanalAksam, 'Akşam hatırlatması',
      description: 'Bölgende çevrimiçi kişi bildirimi',
      importance: Importance.defaultImportance,
    ));
    await and?.requestNotificationsPermission();
    _bldHazir = true;
  } catch (_) {}
}

NotificationDetails _bldAyrinti(String kanal, String ad) => NotificationDetails(
      android: AndroidNotificationDetails(
        kanal, ad,
        importance: Importance.max, priority: Priority.high,
        playSound: true, enableVibration: true,
        styleInformation: const BigTextStyleInformation(''),
      ),
    );

Future<void> bldGoster(int id, String baslik, String metin) async {
  try {
    await bldKur();
    await kBld.show(id, baslik, metin, _bldAyrinti(kBldKanal, 'Beğeni, eşleşme ve mesaj'));
  } catch (_) {}
}

// 10) Akşam 19:00-23:00 arasında rastgele saat — önümüzdeki 7 gün için zamanlanır.
// AlarmManager kullanıldığı için uygulama kapalı olsa da bildirim düşer.
Future<void> bldAksamZamanla() async {
  try {
    await bldKur();
    final simdi = tz.TZDateTime.now(tz.local);
    for (var g = 0; g < 7; g++) {
      final gun = simdi.add(Duration(days: g));
      final tohum = gun.year * 10000 + gun.month * 100 + gun.day;
      final dk = 19 * 60 + Random(tohum).nextInt(225); // 19:00 - 22:45
      var an = tz.TZDateTime(tz.local, gun.year, gun.month, gun.day, dk ~/ 60, dk % 60);
      if (!an.isAfter(simdi)) continue;
      try { await kBld.cancel(1900 + g); } catch (_) {}
      await kBld.zonedSchedule(
        1900 + g,
        'Bölgende hareket var 🔥',
        'Yakınında çok kişi şu an çevrimiçi — hemen bir bak!',
        an,
        _bldAyrinti(kBldKanalAksam, 'Akşam hatırlatması'),
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        uiLocalNotificationDateInterpretation:
            UILocalNotificationDateInterpretation.absoluteTime,
      );
    }
  } catch (_) {}
}

// 9) Sunucuyu yoklar; yeni olay varsa Android bildirimi gösterir.
Future<void> bldYokla() async {
  HttpClient? c;
  try {
    final pref = await SharedPreferences.getInstance();
    final an = pref.getString('blv_bld_anahtar') ?? '';
    if (an.isEmpty) return;
    c = HttpClient();
    c.connectionTimeout = const Duration(seconds: 10);
    final req = await c.getUrl(Uri.parse('$kSite/_uye/bildirim-ozet?k=$an'));
    req.headers.set('accept', 'application/json');
    req.headers.set('user-agent', kUa);
    final res = await req.close();
    final govde = await res.transform(utf8.decoder).join();
    if (res.statusCode != 200) return;
    final j = jsonDecode(govde);
    if (j is! Map || j['ok'] != true) return;
    final olaylar = (j['olaylar'] is List) ? j['olaylar'] as List : const [];
    var id = 1100;
    for (final o in olaylar) {
      if (o is! Map) continue;
      final b = (o['baslik'] ?? '').toString();
      if (b.isEmpty) continue;
      await bldGoster(id++, b, (o['metin'] ?? '').toString());
    }
  } catch (_) {} finally {
    try { c?.close(force: true); } catch (_) {}
  }
}

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Color(0xFF080810),
    systemNavigationBarColor: Color(0xFF080810),
    statusBarIconBrightness: Brightness.light,
  ));
  bldKur().then((_) => bldAksamZamanla());
  fcmKur();
  runApp(const BuluvoApp());
}

class BuluvoApp extends StatelessWidget {
  const BuluvoApp({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Buluvo',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(scaffoldBackgroundColor: const Color(0xFF080810)),
      home: const WebShell(),
    );
  }
}

class WebShell extends StatefulWidget {
  const WebShell({super.key});
  @override
  State<WebShell> createState() => _WebShellState();
}

class _WebShellState extends State<WebShell> with WidgetsBindingObserver {
  late final WebViewController _c;
  final InAppPurchase _iap = InAppPurchase.instance;
  StreamSubscription<List<PurchaseDetails>>? _iapSub;
  bool _hazir = false;
  bool _hata = false;
  bool _koyu = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _webKur();
    _odemeKur();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState durum) {
    super.didChangeAppLifecycleState(durum);
    _onPlanda = durum == AppLifecycleState.resumed;
    if (durum == AppLifecycleState.paused) {
      bldYokla();
    } else if (_onPlanda) {
      bldAksamZamanla();
    }
  }

  @override
  void dispose() {
    _bldSaat?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _iapSub?.cancel();
    super.dispose();
  }

  // 1007: Android kenardan-kenara modunda WebView'de env(safe-area-inset-*) 0 döner.
  // Gerçek sistem çubuğu yüksekliklerini CSS değişkeni olarak sayfaya yazıyoruz.
  double _sonUst = -1, _sonAlt = -1;
  void _bosluklariYaz() {
    if (!mounted) return;
    final mq = MediaQuery.of(context);
    final ust = mq.viewPadding.top, alt = mq.viewPadding.bottom;
    if ((ust - _sonUst).abs() < 0.5 && (alt - _sonAlt).abs() < 0.5) return;
    _sonUst = ust;
    _sonAlt = alt;
    final js = "(function(){try{var h=document.documentElement;"
        "h.style.setProperty('--blv-ust','" + ust.round().toString() + "px');"
        "h.style.setProperty('--blv-alt','" + alt.round().toString() + "px');"
        "h.setAttribute('data-blv-inset','1');}catch(e){}})();";
    _c.runJavaScript(js).catchError((_) {});
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    WidgetsBinding.instance.addPostFrameCallback((_) => _bosluklariYaz());
  }

  void _webKur() {
    final c = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(const Color(0xFF2B1B4D))   // 1015: siyah yerine marka moru
      ..setUserAgent(kUa)
      ..addJavaScriptChannel('BLVNative', onMessageReceived: _jsMesaj)
      ..setNavigationDelegate(NavigationDelegate(
        onPageStarted: (_) {
          if (_hata && mounted) setState(() => _hata = false);
        },
        onProgress: (p) {
          // 1015: sayfa %45'e gelince WebView gorunsun; katmanin kendi BULUVO
          // acilis ekrani boyanmis olur, siyah bekleme biter.
          if (p >= 45 && !_hazir && mounted) setState(() => _hazir = true);
        },
        onPageFinished: (_) {
          _c.runJavaScript('window.BLVNativeReady=true;');
          _sonUst = -1;
          _sonAlt = -1;
          _bosluklariYaz();
          if (!_hazir && mounted) setState(() => _hazir = true);
        },
        onWebResourceError: (err) {
          // Yalnızca ana sayfa yüklenemezse (bağlantı yok / sunucu yok) kendi ekranımız
          if (err.isForMainFrame == true) {
            final k = err.errorType;
            final baglanti = k == WebResourceErrorType.hostLookup ||
                k == WebResourceErrorType.connect ||
                k == WebResourceErrorType.timeout ||
                k == WebResourceErrorType.io ||
                k == WebResourceErrorType.unknown;
            if (baglanti && mounted) {
              setState(() {
                _hata = true;
                _hazir = true;
              });
            }
          }
        },
        onNavigationRequest: _navKarar,
      ))
      ..loadRequest(Uri.parse(kSite));

    if (c.platform is AndroidWebViewController) {
      final a = c.platform as AndroidWebViewController;
      a.setMediaPlaybackRequiresUserGesture(false);
      // <input type="file"> → galeri / kamera (profil fotoğrafı yükleme)
      a.setOnShowFileSelector(_dosyaSec);
      // navigator.geolocation → Android konum izni (bir kez sorulur, kalıcı)
      a.setGeolocationPermissionsPromptCallbacks(
        onShowPrompt: (request) async {
          var st = await Permission.location.status;
          if (!st.isGranted) st = await Permission.location.request();
          return GeolocationPermissionsResponse(
              allow: st.isGranted, retain: true);
        },
        onHidePrompt: () {},
      );
    }
    _c = c;
  }

  Future<List<String>> _dosyaSec(FileSelectorParams params) async {
    try {
      final picker = ImagePicker();
      if (params.isCaptureEnabled) {
        final x = await picker.pickImage(
            source: ImageSource.camera, imageQuality: 85, maxWidth: 1600);
        return x == null ? <String>[] : <String>[Uri.file(x.path).toString()];
      }
      if (params.mode == FileSelectorMode.openMultiple) {
        final xs = await picker.pickMultiImage(imageQuality: 85, maxWidth: 1600);
        return xs.map((x) => Uri.file(x.path).toString()).toList();
      }
      final x = await picker.pickImage(
          source: ImageSource.gallery, imageQuality: 85, maxWidth: 1600);
      return x == null ? <String>[] : <String>[Uri.file(x.path).toString()];
    } catch (_) {
      return <String>[];
    }
  }

  FutureOr<NavigationDecision> _navKarar(NavigationRequest req) async {
    final uri = Uri.tryParse(req.url);
    if (uri == null) return NavigationDecision.navigate;
    final host = uri.host;
    final icerde = host.isEmpty ||
        host == 'buluvo.com' ||
        host.endsWith('.buluvo.com') ||
        host.contains('google.com') ||
        host.contains('facebook.com') ||
        host.contains('gstatic.com');
    if (icerde && (uri.scheme == 'http' || uri.scheme == 'https')) {
      return NavigationDecision.navigate;
    }
    try {
      if (await canLaunchUrl(uri)) {
        await launchUrl(uri, mode: LaunchMode.externalApplication);
      }
    } catch (_) {}
    return NavigationDecision.prevent;
  }

  // ---------------- Google Play Billing ----------------
  void _odemeKur() {
    _iapSub = _iap.purchaseStream.listen(_satinAlmaGuncelle, onError: (_) {});
    _iap.isAvailable();
  }

  void _jsMesaj(JavaScriptMessage m) async {
    try {
      final data = jsonDecode(m.message);
      final sku = (data is Map && data['sku'] != null)
          ? data['sku'].toString()
          : null;
      if (sku != null && sku.isNotEmpty) {
        await _satinAl(sku);
      }
      if (data is Map && data['tema'] != null) {
        _temaUygula(data['tema'].toString() == 'dark');
      }
      if (data is Map && data['googleGiris'] == true) {
        await _googleGiris();
      }
      // 1009: katman, oturumlu üyenin bildirim anahtarını verir
      if (data is Map && data['bildirimAnahtar'] != null) {
        await _bildirimAnahtarKaydet(data['bildirimAnahtar'].toString());
      }
    } catch (_) {}
  }

  // 1009: bildirim anahtarını sakla, izni iste, yoklamayı başlat.
  Timer? _bldSaat;
  Future<void> _bildirimAnahtarKaydet(String an) async {
    if (an.length < 30) return;
    try {
      final pref = await SharedPreferences.getInstance();
      final eski = pref.getString('blv_bld_anahtar');
      if (eski != an) await pref.setString('blv_bld_anahtar', an);
      await Permission.notification.request();
      await bldKur();
      await bldAksamZamanla();
      _bldSaatKur();
      _fcmTokenGonder();
      try {
        FirebaseMessaging.instance.onTokenRefresh.listen((_) => _fcmTokenGonder());
      } catch (_) {}
    } catch (_) {}
  }

  // 1010: FCM cihaz token'ını sayfanın içinden gönder (oturum çerezi WebView'de).
  String? _sonFcm;
  Future<void> _fcmTokenGonder() async {
    try {
      final tk = await fcmToken();
      if (tk == null || tk.length < 50 || tk == _sonFcm) return;
      _sonFcm = tk;
      final g = jsonEncode(tk);
      await _c.runJavaScript(
        "try{fetch('/_uye/fcm-kayit',{method:'POST',headers:{'content-type':'application/json'},"
        "body:JSON.stringify({token:" + g + ",platform:'android'})});}catch(e){}",
      );
    } catch (_) {}
  }

  // Uygulama arka plandayken 25 sn'de bir yoklar; ön planda sayfa kendi
  // bildirim şeridini gösterdiği için bildirim basmaz.
  void _bldSaatKur() {
    _bldSaat?.cancel();
    _bldSaat = Timer.periodic(const Duration(seconds: 25), (_) {
      if (_onPlanda) return;
      bldYokla();
    });
  }
  bool _onPlanda = true;

  // 1008: cihazdaki açık Google hesabıyla giriş.
  // Sunucudan web istemci kimliğini alır, Google'ın kendi hesap seçicisini açar,
  // idToken'ı WebView İÇİNDEN gönderir (oturum çerezi WebView'e düşsün diye).
  bool _gGiris = false;
  Future<String?> _googleIstemciId() async {
    try {
      final c = HttpClient();
      c.connectionTimeout = const Duration(seconds: 8);
      final req = await c.getUrl(Uri.parse('$kSite/_uye/google-ayar'));
      req.headers.set('accept', 'application/json');
      final res = await req.close();
      final govde = await res.transform(utf8.decoder).join();
      c.close();
      final j = jsonDecode(govde);
      if (j is Map && j['ok'] == true && j['clientId'] != null) {
        return j['clientId'].toString();
      }
    } catch (_) {}
    return null;
  }

  // 1013: her başarısızlık aşaması sunucuya bildirilir ve web akışına düşerken
  // seçilen e-posta login_hint olarak taşınır (kullanıcı maili tekrar yazmasın).
  Future<void> _googleHataBildir(String asama, String hata) async {
    try {
      final c = HttpClient();
      c.connectionTimeout = const Duration(seconds: 5);
      final req = await c.postUrl(Uri.parse('$kSite/_api/google-native-hata'));
      req.headers.set('content-type', 'application/json');
      req.add(utf8.encode(jsonEncode({
        'asama': asama,
        'hata': hata,
        'surum': '1016',
        'cihaz': Platform.operatingSystem + ' ' + Platform.operatingSystemVersion,
      })));
      final res = await req.close();
      await res.drain();
      c.close();
    } catch (_) {}
  }

  Future<void> _googleGiris() async {
    if (_gGiris) return;
    _gGiris = true;
    String? mail;
    final int _t0 = DateTime.now().millisecondsSinceEpoch;
    await _googleHataBildir('basladi', 'yerel akis basladi');   // 1016
    try {
      final id = await _googleIstemciId();
      if (id == null || id.isEmpty) {
        await _googleHataBildir('istemci-id', 'google-ayar clientId bos');
        _googleWebeDus(null); return;
      }
      // 1015: google_sign_in 7 — Android Credential Manager.
      // Eski (legacy) Google Sign-In API kapatiliyor; yeni Android surumlerinde
      // yapilandirma dogru olsa bile DEVELOPER_ERROR (10) donuyordu. Yeni API
      // uygulamanin ICINDE alttan hesap secici aciyor, tarayici acilmiyor.
      final gs = GoogleSignIn.instance;
      try {
        await gs.initialize(serverClientId: id);
      } catch (e) {
        await _googleHataBildir('initialize', e.toString());
        _googleWebeDus(null); return;
      }
      if (!gs.supportsAuthenticate()) {
        await _googleHataBildir('destek', 'authenticate desteklenmiyor');
        _googleWebeDus(null); return;
      }
      GoogleSignInAccount hesap;
      try {
        hesap = await gs.authenticate();
      } on GoogleSignInException catch (e) {
        final int _ge = DateTime.now().millisecondsSinceEpoch - _t0;
        if (e.code == GoogleSignInExceptionCode.canceled) {
          // 1016: 'canceled' hem gercek vazgecis hem de sessiz basarisizlik
          // olabiliyor. Kullanici hesap secmeye vakit bulduysa (1,5 sn+)
          // bunu basarisizlik sayip tarayici sekmesine dusuyoruz.
          await _googleHataBildir('vazgecildi', 'sure=' + _ge.toString() + 'ms');
          if (_ge >= 1500) { _googleWebeDus(null); }
          return;
        }
        await _googleHataBildir('authenticate', e.code.toString() + ' ' + (e.description ?? ''));
        _googleWebeDus(null); return;
      } catch (e) {
        await _googleHataBildir('authenticate', e.toString());
        _googleWebeDus(null); return;
      }
      mail = hesap.email;
      String? tk;
      try {
        tk = hesap.authentication.idToken;
      } catch (e) {
        await _googleHataBildir('authentication', e.toString());
        _googleWebeDus(mail); return;
      }
      if (tk == null || tk.isEmpty) {
        await _googleHataBildir('idToken', 'idToken bos (serverClientId=' + id + ')');
        _googleWebeDus(mail); return;
      }
      final String mailGuvenli =
          (mail ?? '').replaceAll(RegExp(r"[^A-Za-z0-9@._+-]"), '');
      final hintJs = mailGuvenli.isEmpty
          ? "''"
          : "'?login_hint=' + encodeURIComponent('" + mailGuvenli + "')";
      final js = "(function(){var H=" + hintJs + ";function D(k){try{fetch('/_api/google-native-hata',"
          "{method:'POST',headers:{'content-type':'application/json'},"
          "body:JSON.stringify({asama:'sunucu',hata:String(k||''),surum:'1016'})});}catch(e){}"
          "location.href='/auth/google'+H;}"
          "try{fetch('/_api/google-native',{method:'POST',headers:{'content-type':'application/json'},"
          "body:JSON.stringify({idToken:'" + tk + "'})}).then(function(r){return r.json();}).then(function(j){"
          "if(j&&j.ok){location.href=(j.yon||'/');}else{D(j&&j.hata);}})"
          ".catch(function(e){D('fetch:'+e);});}catch(e){D('js:'+e);}})();";
      await _c.runJavaScript(js);
    } catch (e) {
      await _googleHataBildir('genel', e.toString());
      _googleWebeDus(mail);
    } finally {
      _gGiris = false;
    }
  }

  // 1014: Google akisi artik DIS tarayicida. Gomulu WebView'de Google OAuth'u
  // engelleyebiliyor, yerel SDK ise imza uyusmazliginda DEVELOPER_ERROR (10)
  // veriyor. Dis tarayicida acip oturumu tek kullanimlik anahtarla geri aliyoruz.
  bool _gBekle = false;

  String _nonceUret() {
    const h = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
    final r = Random.secure();
    final b = StringBuffer();
    for (var i = 0; i < 32; i++) {
      b.write(h[r.nextInt(h.length)]);
    }
    return b.toString();
  }

  void _googleWebeDus([String? eposta]) {
    _googleDisTarayici(eposta);
  }

  Future<void> _googleDisTarayici([String? eposta]) async {
    if (_gBekle) return;
    _gBekle = true;
    final n = _nonceUret();
    var adres = kSite + '/auth/google?app=' + n;
    if (eposta != null && eposta.isNotEmpty) {
      adres += '&login_hint=' + Uri.encodeQueryComponent(eposta);
    }
    try {
      // 1015: ayri tarayici uygulamasi yerine uygulama ici sekme (Custom Tab)
      await launchUrl(Uri.parse(adres), mode: LaunchMode.inAppBrowserView);
    } catch (e) {
      _gBekle = false;
      await _googleHataBildir('dis-tarayici', e.toString());
      try { _c.runJavaScript("location.href='/auth/google';"); } catch (_) {}
      return;
    }
    for (var i = 0; i < 90; i++) {
      await Future.delayed(const Duration(seconds: 2));
      String? tk;
      try {
        final c = HttpClient();
        c.connectionTimeout = const Duration(seconds: 5);
        final req = await c.getUrl(Uri.parse(kSite + '/_api/app-oturum?n=' + n));
        final res = await req.close();
        final govde = await res.transform(utf8.decoder).join();
        c.close();
        final j = jsonDecode(govde);
        if (j is Map && j['ok'] == true && j['token'] != null) {
          tk = j['token'].toString();
        }
      } catch (_) {}
      if (tk != null && tk.isNotEmpty) {
        try {
          await WebViewCookieManager().setCookie(WebViewCookie(
            name: 'buluvo_session',
            value: tk,
            domain: Uri.parse(kSite).host,
            path: '/',
          ));
        } catch (_) {}
        try { await closeInAppWebView(); } catch (_) {}
        try { await _c.loadRequest(Uri.parse(kSite + '/')); } catch (_) {}
        _gBekle = false;
        return;
      }
    }
    _gBekle = false;
  }

  Future<void> _satinAl(String sku) async {
    try {
      final bool varMi = await _iap.isAvailable();
      if (!varMi) {
        _webHata('Google Play ödemesi bu cihazda kullanılamıyor.');
        return;
      }
      final resp = await _iap.queryProductDetails({sku});
      if (resp.productDetails.isEmpty) {
        _webHata('Ürün bulunamadı (Play Console\'da etkin/yayılmış olmalı).');
        return;
      }
      final param = PurchaseParam(productDetails: resp.productDetails.first);
      await _iap.buyConsumable(purchaseParam: param, autoConsume: true);
    } catch (e) {
      _webHata(e.toString());
    }
  }

  void _satinAlmaGuncelle(List<PurchaseDetails> list) {
    for (final p in list) {
      if (p.status == PurchaseStatus.pending) continue;
      if (p.status == PurchaseStatus.error) {
        _webHata(p.error?.message ?? 'Satın alma hatası');
      } else if (p.status == PurchaseStatus.canceled) {
        _webHata('iptal');
      } else if (p.status == PurchaseStatus.purchased ||
          p.status == PurchaseStatus.restored) {
        final sku = jsonEncode(p.productID);
        final tok = jsonEncode(p.verificationData.serverVerificationData);
        _c.runJavaScript(
            'window.blvPlayDogrula && window.blvPlayDogrula($sku,$tok);');
      }
      if (p.pendingCompletePurchase) {
        _iap.completePurchase(p);
      }
    }
  }

  void _webHata(String msg) {
    final j = jsonEncode(msg);
    _c.runJavaScript('window.blvPlayHata && window.blvPlayHata($j);');
  }

  // ---------------- Tema → durum çubuğu ----------------
  void _temaUygula(bool koyu) {
    if (_koyu == koyu) return;
    if (mounted) setState(() => _koyu = koyu);
    SystemChrome.setSystemUIOverlayStyle(SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: koyu ? Brightness.light : Brightness.dark,
      statusBarBrightness: koyu ? Brightness.dark : Brightness.light,
      systemNavigationBarColor:
          koyu ? const Color(0xFF080810) : const Color(0xFFF7F5FC),
      systemNavigationBarIconBrightness:
          koyu ? Brightness.light : Brightness.dark,
    ));
  }

  void _tekrarDene() {
    setState(() {
      _hata = false;
      _hazir = false;
    });
    _c.loadRequest(Uri.parse(kSite));
  }

  // ---------------- UI ----------------
  Future<bool> _geri() async {
    if (await _c.canGoBack()) {
      _c.goBack();
      return false;
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop) return;
        final cikabilir = await _geri();
        if (cikabilir && mounted) {
          SystemNavigator.pop();
        }
      },
      child: Scaffold(
        // 1007: klavye açılınca sayfa anında yeniden boyutlanır
        resizeToAvoidBottomInset: true,
        backgroundColor:
            _koyu ? const Color(0xFF080810) : const Color(0xFFF7F5FC),
        body: SafeArea(
          top: false,
          bottom: false,
          child: Stack(
            children: [
              WebViewWidget(controller: _c),
              if (_hata) _BaglantiYok(onTekrar: _tekrarDene),
              if (!_hazir) const _Splash(),
            ],
          ),
        ),
      ),
    );
  }
}

class _Splash extends StatelessWidget {
  const _Splash();
  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: [Color(0xFF2B1B4D), Color(0xFF5B2B63), Color(0xFF8E2F63)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 96,
              height: 96,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(26),
                gradient: const LinearGradient(
                  colors: [Color(0xFFEC4899), Color(0xFF8B5CF6)],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
              ),
              child: const Icon(Icons.favorite, color: Colors.white, size: 52),
            ),
            const SizedBox(height: 22),
            const Text('Buluvo',
                style: TextStyle(
                    color: Colors.white,
                    fontSize: 24,
                    fontWeight: FontWeight.w800)),
            const SizedBox(height: 18),
            const SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(
                  strokeWidth: 2.4, color: Color(0xFF8B5CF6)),
            ),
          ],
        ),
      ),
    );
  }
}

class _BaglantiYok extends StatelessWidget {
  final VoidCallback onTekrar;
  const _BaglantiYok({required this.onTekrar});
  @override
  Widget build(BuildContext context) {
    return Container(
      color: const Color(0xFF080810),
      padding: const EdgeInsets.symmetric(horizontal: 32),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.wifi_off_rounded,
                color: Color(0xFF8B5CF6), size: 56),
            const SizedBox(height: 18),
            const Text('Bağlantı yok',
                style: TextStyle(
                    color: Colors.white,
                    fontSize: 20,
                    fontWeight: FontWeight.w800)),
            const SizedBox(height: 8),
            const Text(
              'İnternet bağlantını kontrol edip tekrar dene.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Color(0xFFA49FBE), fontSize: 14),
            ),
            const SizedBox(height: 22),
            SizedBox(
              height: 46,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  gradient: const LinearGradient(
                      colors: [Color(0xFF9333EA), Color(0xFFEC4899)]),
                ),
                child: TextButton(
                  onPressed: onTekrar,
                  style: TextButton.styleFrom(
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(horizontal: 28)),
                  child: const Text('Tekrar dene',
                      style: TextStyle(
                          fontSize: 15, fontWeight: FontWeight.w800)),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
