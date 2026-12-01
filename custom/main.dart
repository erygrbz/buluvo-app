// Buluvo — Native WebView kabuğu (TAM sürüm).
// Tam ekran WebView (adres çubuğu yok) + native splash + geri tuşu + foto yükleme
// + dış link + native Google Play Billing köprüsü
// + k83: bağlantı yok ekranı, tema → durum çubuğu, yakınlaştırma kapalı.
//
// Ödeme köprüsü: katman (BuluvoApp UA'sını tanıyınca) "Google Play ile öde"
//   butonunu window.BLVNative.postMessage(JSON{sku}) çağırır. Flutter native
//   satın almayı yapar, jetonu web'e verir (window.blvPlayDogrula), web
//   /_odeme/play/dogrula'ya (çerezle) gönderir, başarı ekranını gösterir.

import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:image_picker/image_picker.dart';

const String kSite = 'https://buluvo.com';
const String kUa =
    'Mozilla/5.0 (Linux; Android 13; Buluvo) AppleWebKit/537.36 (KHTML, like Gecko) '
    'Chrome/122.0.0.0 Mobile Safari/537.36 BuluvoApp/1.0';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Color(0xFF080810),
    systemNavigationBarColor: Color(0xFF080810),
    statusBarIconBrightness: Brightness.light,
  ));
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

class _WebShellState extends State<WebShell> {
  late final WebViewController _c;
  final InAppPurchase _iap = InAppPurchase.instance;
  StreamSubscription<List<PurchaseDetails>>? _iapSub;
  bool _hazir = false;
  bool _hata = false;
  bool _koyu = true;

  @override
  void initState() {
    super.initState();
    _webKur();
    _odemeKur();
  }

  @override
  void dispose() {
    _iapSub?.cancel();
    super.dispose();
  }

  void _webKur() {
    final c = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(const Color(0xFF080810))
      ..setUserAgent(kUa)
      ..addJavaScriptChannel('BLVNative', onMessageReceived: _jsMesaj)
      ..setNavigationDelegate(NavigationDelegate(
        onPageStarted: (_) {
          if (_hata && mounted) setState(() => _hata = false);
        },
        onPageFinished: (_) {
          _c.runJavaScript('window.BLVNativeReady=true;');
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
    } catch (_) {}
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
      color: const Color(0xFF080810),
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
// Buluvo — Native WebView kabuğu (TAM sürüm).
// Tam ekran WebView (adres çubuğu yok) + native splash + geri tuşu + foto yükleme
// + dış link + native Google Play Billing köprüsü.
//
// Ödeme köprüsü: katman (BuluvoApp UA'sını tanıyınca) "Google Play ile öde"
//   butonunu window.BLVNative.postMessage(JSON{sku}) çağırır. Flutter native
//   satın almayı yapar, jetonu web'e verir (window.blvPlayDogrula), web
//   /_odeme/play/dogrula'ya (çerezle) gönderir, başarı ekranını gösterir.

import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:image_picker/image_picker.dart';

const String kSite = 'https://buluvo.com';
const String kUa =
    'Mozilla/5.0 (Linux; Android 13; Buluvo) AppleWebKit/537.36 (KHTML, like Gecko) '
    'Chrome/122.0.0.0 Mobile Safari/537.36 BuluvoApp/1.0';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Color(0xFF080810),
    systemNavigationBarColor: Color(0xFF080810),
    statusBarIconBrightness: Brightness.light,
  ));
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

class _WebShellState extends State<WebShell> {
  late final WebViewController _c;
  final InAppPurchase _iap = InAppPurchase.instance;
  StreamSubscription<List<PurchaseDetails>>? _iapSub;
  bool _hazir = false;

  @override
  void initState() {
    super.initState();
    _webKur();
    _odemeKur();
  }

  @override
  void dispose() {
    _iapSub?.cancel();
    super.dispose();
  }

  void _webKur() {
    final c = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(const Color(0xFF080810))
      ..setUserAgent(kUa)
      ..addJavaScriptChannel('BLVNative', onMessageReceived: _jsMesaj)
      ..setNavigationDelegate(NavigationDelegate(
        onPageFinished: (_) {
          _c.runJavaScript('window.BLVNativeReady=true;');
          if (!_hazir && mounted) setState(() => _hazir = true);
        },
        onWebResourceError: (_) {
          if (!_hazir && mounted) setState(() => _hazir = true);
        },
        onNavigationRequest: _navKarar,
      ))
      ..loadRequest(Uri.parse(kSite));

    if (c.platform is AndroidWebViewController) {
      final a = c.platform as AndroidWebViewController;
      a.setMediaPlaybackRequiresUserGesture(false);
      // <input type="file"> → galeri / kamera (profil fotoğrafı yükleme)
      a.setOnShowFileSelector(_dosyaSec);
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
    } catch (_) {}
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
        backgroundColor: const Color(0xFF080810),
        body: SafeArea(
          top: false,
          bottom: false,
          child: Stack(
            children: [
              WebViewWidget(controller: _c),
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
      color: const Color(0xFF080810),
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
