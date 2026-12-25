import 'package:flutter/widgets.dart';

import '../models/settings_model.dart';
import 'app_language_app.dart';
import 'app_language_dialogs.dart';
import 'app_language_extra.dart';
import 'app_language_more.dart';
import 'app_language_settings.dart';

export '../models/settings_model.dart' show AppLanguage;

/// App interface language (Settings > Appearance & Themes > Language).
/// English is the source/fallback; Spanish, Arabic (RTL), French, German,
/// Hindi live in the core/settings/app dictionaries; Portuguese, Italian,
/// Japanese, Korean, Chinese (Simplified) live in app_language_extra.dart;
/// Russian, Turkish, Indonesian, Urdu (RTL), Bengali live in
/// app_language_more.dart (covering dialog strings too), all keyed by the
/// same English strings.

extension AppLanguageInfo on AppLanguage {
  String get code => switch (this) {
        AppLanguage.english => 'en',
        AppLanguage.spanish => 'es',
        AppLanguage.arabic => 'ar',
        AppLanguage.french => 'fr',
        AppLanguage.german => 'de',
        AppLanguage.hindi => 'hi',
        AppLanguage.portuguese => 'pt',
        AppLanguage.italian => 'it',
        AppLanguage.japanese => 'ja',
        AppLanguage.korean => 'ko',
        AppLanguage.chinese => 'zh',
        AppLanguage.russian => 'ru',
        AppLanguage.turkish => 'tr',
        AppLanguage.indonesian => 'id',
        AppLanguage.urdu => 'ur',
        AppLanguage.bengali => 'bn',
      };
  String get nativeName => switch (this) {
        AppLanguage.english => 'English',
        AppLanguage.spanish => 'Español',
        AppLanguage.arabic => 'العربية',
        AppLanguage.french => 'Français',
        AppLanguage.german => 'Deutsch',
        AppLanguage.hindi => 'हिन्दी',
        AppLanguage.portuguese => 'Português',
        AppLanguage.italian => 'Italiano',
        AppLanguage.japanese => '日本語',
        AppLanguage.korean => '한국어',
        AppLanguage.chinese => '中文（简体）',
        AppLanguage.russian => 'Русский',
        AppLanguage.turkish => 'Türkçe',
        AppLanguage.indonesian => 'Bahasa Indonesia',
        AppLanguage.urdu => 'اردو',
        AppLanguage.bengali => 'বাংলা',
      };
  Locale get locale => Locale(code);
  bool get isRtl => this == AppLanguage.arabic || this == AppLanguage.urdu;
  TextDirection get direction =>
      isRtl ? TextDirection.rtl : TextDirection.ltr;
}

/// Current language, set from settings in OxideApp.build. A plain static
/// (like OxideColors/OxideMotion) so shared kit widgets can translate
/// without every call site threading a locale through.
class AppStrings {
  AppStrings._();
  static final ValueNotifier<AppLanguage> notifier =
      ValueNotifier(AppLanguage.english);
  static AppLanguage get current => notifier.value;
  static set current(AppLanguage v) => notifier.value = v;

  static String tr(String english) {
    if (current == AppLanguage.english) return english;
    // Russian..Bengali columns live in the more dictionary, which also
    // covers every dialog string.
    if (current.index >= AppLanguage.russian.index) {
      final row = oxideMoreStrings[english];
      if (row == null) return english; // honest fallback, never blank
      return row[current.index - AppLanguage.russian.index];
    }
    // Dialog dictionary carries the first ten non-English columns.
    final dialogRow = oxideDialogStrings[english];
    if (dialogRow != null) return dialogRow[current.index - 1];
    // Portuguese..Chinese columns live in the extra dictionary.
    if (current.index >= AppLanguage.portuguese.index &&
        current.index < AppLanguage.russian.index) {
      final row = oxideExtraStrings[english];
      if (row == null) return english; // honest fallback, never blank
      return row[current.index - AppLanguage.portuguese.index];
    }
    final row = _t[english] ?? oxideSettingsStrings[english] ?? oxideAppStrings[english];
    if (row == null) return english; // honest fallback, never blank
    return row[current.index - 1];
  }

  /// Translate an interpolated template: `'Clear "{0}"?'.trf([name])`.
  /// The English template is the dictionary key; translations keep the
  /// same {0}, {1}, ... placeholders so word order can move per language.
  static String trf(String template, List<Object?> args) {
    var out = tr(template);
    for (var i = 0; i < args.length; i++) {
      out = out.replaceAll('{$i}', '${args[i]}');
    }
    return out;
  }
}

extension AppStringTr on String {
  String get tr => AppStrings.tr(this);
  String trf(List<Object?> args) => AppStrings.trf(this, args);
}

/// English -> [Spanish, Arabic, French, German, Hindi].
/// Core surfaces: Settings root + Appearance, Home, menu, common actions.
/// Deep Settings/dialog strings live in app_language_settings.dart;
/// remaining app surfaces (Home/browser/downloads/reader/menus/toasts)
/// live in app_language_app.dart.
const Map<String, List<String>> _t = {
  'Language': ['Idioma', 'اللغة', 'Langue', 'Sprache', 'भाषा'],
  'App language': ['Idioma de la aplicación', 'لغة التطبيق', "Langue de l'application", 'App-Sprache', 'ऐप की भाषा'],
  'Settings': ['Ajustes', 'الإعدادات', 'Paramètres', 'Einstellungen', 'सेटिंग्स'],
  'Appearance & Themes': ['Apariencia y temas', 'المظهر والسمات', 'Apparence et thèmes', 'Aussehen & Designs', 'रूप और थीम'],
  'Dark mode, tab layout': ['Modo oscuro, diseño de pestañas', 'الوضع الداكن، تخطيط علامات التبويب', 'Mode sombre, disposition des onglets', 'Dunkelmodus, Tab-Layout', 'डार्क मोड, टैब लेआउट'],
  'Theme mode': ['Modo de tema', 'وضع السمة', 'Mode de thème', 'Designmodus', 'थीम मोड'],
  'App icon': ['Icono de la aplicación', 'أيقونة التطبيق', "Icône de l'application", 'App-Symbol', 'ऐप आइकन'],
  'Home wallpaper': ['Fondo de inicio', 'خلفية الشاشة الرئيسية', "Fond d'écran d'accueil", 'Startseiten-Hintergrund', 'होम वॉलपेपर'],
  'Your photo wallpaper': ['Tu foto de fondo', 'خلفية صورتك', 'Votre photo en fond', 'Ihr Foto als Hintergrund', 'आपकी फ़ोटो वॉलपेपर'],
  'Clock & greeting on Home': ['Reloj y saludo en Inicio', 'الساعة والتحية في الرئيسية', "Horloge et salutation sur l'accueil", 'Uhr & Begrüßung auf der Startseite', 'होम पर घड़ी और अभिवादन'],
  'Shown': ['Visible', 'ظاهر', 'Affiché', 'Angezeigt', 'दिख रहा है'],
  'Hidden': ['Oculto', 'مخفي', 'Masqué', 'Ausgeblendet', 'छिपा हुआ'],
  'Wallpaper dim': ['Oscurecer fondo', 'تعتيم الخلفية', 'Assombrir le fond', 'Hintergrund abdunkeln', 'वॉलपेपर मंद करें'],
  'Remove wallpaper': ['Quitar fondo', 'إزالة الخلفية', 'Retirer le fond', 'Hintergrund entfernen', 'वॉलपेपर हटाएँ'],
  'Deletes the copied image from Oxide.': ['Elimina la imagen copiada de Oxide.', 'يحذف الصورة المنسوخة من Oxide.', "Supprime l'image copiée d'Oxide.", 'Löscht das kopierte Bild aus Oxide.', 'Oxide से कॉपी की गई छवि हटाता है।'],
  'Address bar position': ['Posición de la barra de direcciones', 'موضع شريط العنوان', "Position de la barre d'adresse", 'Position der Adressleiste', 'पता बार की स्थिति'],
  'Bottom bar style': ['Estilo de la barra inferior', 'نمط الشريط السفلي', 'Style de la barre inférieure', 'Stil der unteren Leiste', 'निचली बार की शैली'],
  'Layout / Display': ['Diseño / Pantalla', 'التخطيط / العرض', 'Disposition / Affichage', 'Layout / Anzeige', 'लेआउट / डिस्प्ले'],
  'Floating Bottom Dock': ['Dock inferior flotante', 'شريط سفلي عائم', 'Barre inférieure flottante', 'Schwebendes unteres Dock', 'फ़्लोटिंग निचला डॉक'],
  'Toolbar Shortcut': ['Acceso directo de la barra', 'اختصار شريط الأدوات', "Raccourci de barre d'outils", 'Symbolleisten-Verknüpfung', 'टूलबार शॉर्टकट'],
  'None (Default)': ['Ninguno (predeterminado)', 'لا شيء (افتراضي)', 'Aucun (par défaut)', 'Keiner (Standard)', 'कोई नहीं (डिफ़ॉल्ट)'],
  'Customise Toolbar & Menu': ['Personalizar barra y menú', 'تخصيص شريط الأدوات والقائمة', "Personnaliser la barre et le menu", 'Symbolleiste & Menü anpassen', 'टूलबार और मेनू अनुकूलित करें'],
  'Reorder or hide toolbar buttons and menu rows.': ['Reordena u oculta botones y filas del menú.', 'أعد ترتيب أزرار شريط الأدوات وصفوف القائمة أو أخفها.', 'Réorganisez ou masquez les boutons et les lignes du menu.', 'Symbolleisten-Schaltflächen und Menüzeilen neu ordnen oder ausblenden.', 'टूलबार बटन और मेनू पंक्तियाँ पुनः व्यवस्थित या छिपाएँ।'],
  'Show Home Button': ['Mostrar botón de inicio', 'إظهار زر الرئيسية', "Afficher le bouton d'accueil", 'Start-Schaltfläche anzeigen', 'होम बटन दिखाएँ'],
  'Home button beside the address bar. Long-press it to remove.': ['Botón de inicio junto a la barra de direcciones. Mantén pulsado para quitarlo.', 'زر الرئيسية بجانب شريط العنوان. اضغط مطولاً لإزالته.', "Bouton d'accueil à côté de la barre d'adresse. Appui long pour le retirer.", 'Start-Schaltfläche neben der Adressleiste. Zum Entfernen lange drücken.', 'पता बार के पास होम बटन। हटाने के लिए देर तक दबाएँ।'],
  'Show Privacy Shield Stats on Home': ['Mostrar estadísticas de Shield en Inicio', 'إظهار إحصاءات الدرع في الرئيسية', "Afficher les statistiques Shield sur l'accueil", 'Shield-Statistiken auf der Startseite anzeigen', 'होम पर Shield आँकड़े दिखाएँ'],
  'Glass': ['Cristal', 'الزجاج', 'Verre', 'Glas', 'ग्लास'],
  'Animation Speed': ['Velocidad de animación', 'سرعة الحركة', "Vitesse d'animation", 'Animationsgeschwindigkeit', 'एनिमेशन गति'],
  'Search engine': ['Motor de búsqueda', 'محرك البحث', 'Moteur de recherche', 'Suchmaschine', 'खोज इंजन'],
  'Passwords & Autofill': ['Contraseñas y autocompletado', 'كلمات المرور والملء التلقائي', 'Mots de passe et remplissage auto', 'Passwörter & AutoAusfüllen', 'पासवर्ड और ऑटोफ़िल'],
  'Saved passwords, payment info': ['Contraseñas guardadas, datos de pago', 'كلمات المرور المحفوظة ومعلومات الدفع', 'Mots de passe enregistrés, paiement', 'Gespeicherte Passwörter, Zahlungsdaten', 'सहेजे गए पासवर्ड, भुगतान जानकारी'],
  'Tabs & Navigation': ['Pestañas y navegación', 'علامات التبويب والتنقل', 'Onglets et navigation', 'Tabs & Navigation', 'टैब और नेविगेशन'],
  'Grid view, tab behavior': ['Vista en cuadrícula, comportamiento de pestañas', 'عرض شبكي، سلوك علامات التبويب', 'Vue grille, comportement des onglets', 'Rasteransicht, Tab-Verhalten', 'ग्रिड दृश्य, टैब व्यवहार'],
  'Oxide Shields': ['Escudos de Oxide', 'دروع Oxide', 'Boucliers Oxide', 'Oxide Shields', 'Oxide Shields'],
  'Built-in tracker & script blocking': ['Bloqueo integrado de rastreadores y scripts', 'حظر مدمج للمتتبعات والبرامج النصية', 'Blocage intégré des traceurs et scripts', 'Integrierte Tracker- & Skript-Blockierung', 'अंतर्निहित ट्रैकर और स्क्रिप्ट अवरोध'],
  'Privacy & Security': ['Privacidad y seguridad', 'الخصوصية والأمان', 'Confidentialité et sécurité', 'Datenschutz & Sicherheit', 'गोपनीयता और सुरक्षा'],
  'Clear browsing data, HTTPS-Only, DNS': ['Borrar datos, solo HTTPS, DNS', 'مسح بيانات التصفح، HTTPS فقط، DNS', 'Effacer les données, HTTPS uniquement, DNS', 'Browserdaten löschen, Nur-HTTPS, DNS', 'ब्राउज़िंग डेटा साफ़ करें, केवल HTTPS, DNS'],
  'Identity Shield': ['Escudo de identidad', 'درع الهوية', "Bouclier d'identité", 'Identitäts-Shield', 'पहचान Shield'],
  'Sites see a chosen phone, not yours': ['Los sitios ven un teléfono elegido, no el tuyo', 'ترى المواقع هاتفاً مختاراً، لا هاتفك', 'Les sites voient un téléphone choisi, pas le vôtre', 'Websites sehen ein gewähltes Handy, nicht Ihres', 'साइटें चुना हुआ फ़ोन देखती हैं, आपका नहीं'],
  'Burn Session on Exit': ['Quemar sesión al salir', 'حرق الجلسة عند الخروج', 'Brûler la session à la sortie', 'Sitzung beim Beenden verbrennen', 'बाहर निकलने पर सत्र जलाएँ'],
  'Automatically wipe cache & cookies': ['Borrar caché y cookies automáticamente', 'مسح ذاكرة التخزين المؤقت وملفات تعريف الارتباط تلقائياً', 'Effacer automatiquement le cache et les cookies', 'Cache & Cookies automatisch löschen', 'कैश और कुकीज़ अपने आप साफ़ करें'],
  'Site settings': ['Ajustes del sitio', 'إعدادات الموقع', 'Paramètres du site', 'Website-Einstellungen', 'साइट सेटिंग्स'],
  'Permissions, cookies, pop-ups': ['Permisos, cookies, ventanas emergentes', 'الأذونات وملفات تعريف الارتباط والنوافذ المنبثقة', 'Autorisations, cookies, pop-ups', 'Berechtigungen, Cookies, Pop-ups', 'अनुमतियाँ, कुकीज़, पॉप-अप'],
  'Extensions & Add-ons': ['Extensiones y complementos', 'الإضافات والمكونات', 'Extensions et modules', 'Erweiterungen & Add-ons', 'एक्सटेंशन और ऐड-ऑन'],
  'Manage browser extensions': ['Gestionar extensiones del navegador', 'إدارة إضافات المتصفح', 'Gérer les extensions du navigateur', 'Browser-Erweiterungen verwalten', 'ब्राउज़र एक्सटेंशन प्रबंधित करें'],
  'Containers': ['Contenedores', 'الحاويات', 'Conteneurs', 'Container', 'कंटेनर'],
  'Downloads': ['Descargas', 'التنزيلات', 'Téléchargements', 'Downloads', 'डाउनलोड'],
  'Data & Transfer': ['Datos y transferencia', 'البيانات والنقل', 'Données et transfert', 'Daten & Übertragung', 'डेटा और स्थानांतरण'],
  'Import, encrypted backup, restore and sync': ['Importar, copia cifrada, restaurar y sincronizar', 'الاستيراد والنسخ الاحتياطي المشفر والاستعادة والمزامنة', 'Import, sauvegarde chiffrée, restauration et synchro', 'Import, verschlüsseltes Backup, Wiederherstellung und Sync', 'आयात, एन्क्रिप्टेड बैकअप, पुनर्स्थापना और सिंक'],
  'Accessibility': ['Accesibilidad', 'إمكانية الوصول', 'Accessibilité', 'Barrierefreiheit', 'सुगम्यता'],
  'Zoom, reader view, contrast': ['Zoom, vista de lectura, contraste', 'التكبير وعرض القراءة والتباين', 'Zoom, vue lecteur, contraste', 'Zoom, Leseansicht, Kontrast', 'ज़ूम, रीडर दृश्य, कंट्रास्ट'],
  'About Oxide Browser': ['Acerca de Oxide Browser', 'حول متصفح Oxide', "À propos d'Oxide Browser", 'Über Oxide Browser', 'Oxide Browser के बारे में'],
  'BASICS': ['BÁSICO', 'الأساسيات', 'ESSENTIEL', 'GRUNDLAGEN', 'मूल बातें'],
  'PRIVACY & PROTECTION': ['PRIVACIDAD Y PROTECCIÓN', 'الخصوصية والحماية', 'CONFIDENTIALITÉ ET PROTECTION', 'DATENSCHUTZ & SCHUTZ', 'गोपनीयता और सुरक्षा'],
  'ADVANCED': ['AVANZADO', 'متقدم', 'AVANCÉ', 'ERWEITERT', 'उन्नत'],
  'ABOUT': ['ACERCA DE', 'حول', 'À PROPOS', 'ÜBER', 'बारे में'],
  'Back': ['Atrás', 'رجوع', 'Retour', 'Zurück', 'वापस'],
  'Cancel': ['Cancelar', 'إلغاء', 'Annuler', 'Abbrechen', 'रद्द करें'],
  'Save': ['Guardar', 'حفظ', 'Enregistrer', 'Speichern', 'सहेजें'],
  'Add': ['Añadir', 'إضافة', 'Ajouter', 'Hinzufügen', 'जोड़ें'],
  'Remove': ['Quitar', 'إزالة', 'Retirer', 'Entfernen', 'हटाएँ'],
  'Delete': ['Eliminar', 'حذف', 'Supprimer', 'Löschen', 'हटाएँ'],
  'Edit': ['Editar', 'تعديل', 'Modifier', 'Bearbeiten', 'बदलें'],
  'Done': ['Listo', 'تم', 'Terminé', 'Fertig', 'हो गया'],
  'Search': ['Buscar', 'بحث', 'Rechercher', 'Suchen', 'खोजें'],
  'Home': ['Inicio', 'الرئيسية', 'Accueil', 'Start', 'होम'],
  'Private': ['Privado', 'خاص', 'Privé', 'Privat', 'निजी'],
  'Normal': ['Normal', 'عادي', 'Normal', 'Normal', 'सामान्य'],
  'Tor': ['Tor', 'Tor', 'Tor', 'Tor', 'Tor'],
  'New tab': ['Nueva pestaña', 'علامة تبويب جديدة', 'Nouvel onglet', 'Neuer Tab', 'नया टैब'],
  'New private tab': ['Nueva pestaña privada', 'علامة تبويب خاصة جديدة', 'Nouvel onglet privé', 'Neuer privater Tab', 'नया निजी टैब'],
  'New onion tab': ['Nueva pestaña onion', 'علامة تبويب onion جديدة', 'Nouvel onglet onion', 'Neuer Onion-Tab', 'नया onion टैब'],
  'History': ['Historial', 'السجل', 'Historique', 'Verlauf', 'इतिहास'],
  'Bookmarks': ['Marcadores', 'العلامات المرجعية', 'Favoris', 'Lesezeichen', 'बुकमार्क'],
  'Bookmark': ['Marcador', 'علامة مرجعية', 'Favori', 'Lesezeichen', 'बुकमार्क'],
  'Share': ['Compartir', 'مشاركة', 'Partager', 'Teilen', 'साझा करें'],
  'Extensions': ['Extensiones', 'الإضافات', 'Extensions', 'Erweiterungen', 'एक्सटेंशन'],
  'Find in page': ['Buscar en la página', 'البحث في الصفحة', 'Rechercher dans la page', 'Auf Seite suchen', 'पेज में खोजें'],
  'Desktop site': ['Sitio de escritorio', 'موقع سطح المكتب', 'Site bureau', 'Desktop-Website', 'डेस्कटॉप साइट'],
  'Reader Mode': ['Modo de lectura', 'وضع القراءة', 'Mode lecture', 'Lesemodus', 'रीडर मोड'],
  'Translate page': ['Traducir página', 'ترجمة الصفحة', 'Traduire la page', 'Seite übersetzen', 'पेज का अनुवाद करें'],
  'Download media': ['Descargar multimedia', 'تنزيل الوسائط', 'Télécharger le média', 'Medien herunterladen', 'मीडिया डाउनलोड करें'],
  'Recently closed': ['Cerradas recientemente', 'أُغلقت مؤخراً', 'Fermés récemment', 'Zuletzt geschlossen', 'हाल ही में बंद'],
  'Site controls': ['Controles del sitio', 'عناصر التحكم في الموقع', 'Contrôles du site', 'Website-Steuerung', 'साइट नियंत्रण'],
  'Burn': ['Quemar', 'حرق', 'Brûler', 'Verbrennen', 'जलाएँ'],
  'Menu': ['Menú', 'القائمة', 'Menu', 'Menü', 'मेनू'],
  'Forward': ['Adelante', 'تقدم', 'Suivant', 'Vorwärts', 'आगे'],
  'Search or enter address': ['Buscar o introducir dirección', 'ابحث أو أدخل عنواناً', 'Rechercher ou saisir une adresse', 'Suchen oder Adresse eingeben', 'खोजें या पता डालें'],
  'Weather is off': ['El clima está desactivado', 'الطقس متوقف', 'Météo désactivée', 'Wetter ist aus', 'मौसम बंद है'],
  'Tap to add your city': ['Toca para añadir tu ciudad', 'اضغط لإضافة مدينتك', 'Touchez pour ajouter votre ville', 'Tippen, um Ihre Stadt hinzuzufügen', 'अपना शहर जोड़ने के लिए टैप करें'],
  'Nothing playing': ['Nada en reproducción', 'لا شيء قيد التشغيل', 'Rien en lecture', 'Nichts wird abgespielt', 'कुछ नहीं चल रहा'],
  'Focus': ['Enfoque', 'التركيز', 'Concentration', 'Fokus', 'फ़ोकस'],
  'Start a focus session': ['Iniciar una sesión de enfoque', 'بدء جلسة تركيز', 'Démarrer une session de concentration', 'Fokussitzung starten', 'फ़ोकस सत्र शुरू करें'],
  'Your browser, your rules': ['Tu navegador, tus reglas', 'متصفحك، قواعدك', 'Votre navigateur, vos règles', 'Ihr Browser, Ihre Regeln', 'आपका ब्राउज़र, आपके नियम'],
  'Get Started': ['Empezar', 'ابدأ', 'Commencer', 'Los geht’s', 'शुरू करें'],
  'Continue': ['Continuar', 'متابعة', 'Continuer', 'Weiter', 'जारी रखें'],
  'Skip': ['Omitir', 'تخطي', 'Passer', 'Überspringen', 'छोड़ें'],
  'Open Home': ['Abrir Inicio', 'فتح الرئيسية', "Ouvrir l'accueil", 'Startseite öffnen', 'होम खोलें'],
  'No settings match your search.': ['Ningún ajuste coincide con tu búsqueda.', 'لا توجد إعدادات تطابق بحثك.', 'Aucun paramètre ne correspond à votre recherche.', 'Keine Einstellungen entsprechen Ihrer Suche.', 'आपकी खोज से कोई सेटिंग मेल नहीं खाती।'],
  'Clear search': ['Borrar búsqueda', 'مسح البحث', 'Effacer la recherche', 'Suche löschen', 'खोज साफ़ करें'],
  'Search settings': ['Buscar ajustes', 'بحث في الإعدادات', 'Rechercher des paramètres', 'Einstellungen suchen', 'सेटिंग्स खोजें'],
  'Set up': ['Configurar', 'إعداد', 'Configurer', 'Einrichten', 'सेट अप करें'],
  'Set up anonymous encrypted sync': ['Configura la sincronización cifrada anónima', 'إعداد المزامنة المشفرة المجهولة', 'Configurer la synchro chiffrée anonyme', 'Anonyme verschlüsselte Synchronisierung einrichten', 'अनाम एन्क्रिप्टेड सिंक सेट अप करें'],
  'Rows': ['Filas', 'الصفوف', 'Lignes', 'Zeilen', 'पंक्तियाँ'],
  // Monthly security-update reminder (About + startup dialog/notification).
  'Updates': ['Actualizaciones', 'التحديثات', 'Mises à jour', 'Updates', 'अपडेट'],
  'Monthly security update reminder': ['Recordatorio mensual de actualización de seguridad', 'تذكير شهري بتحديث الأمان', 'Rappel mensuel de mise à jour de sécurité', 'Monatliche Erinnerung an Sicherheitsupdates', 'मासिक सुरक्षा अपडेट रिमाइंडर'],
  'Reminds you about once a month to check for a newer Oxide. This reminder works on your phone only. Nothing is sent anywhere.': ['Te recuerda una vez al mes, más o menos, que busques un Oxide más nuevo. Este recordatorio funciona solo en tu teléfono. No se envía nada a ningún sitio.', 'يذكّرك مرة كل شهر تقريباً بالتحقق من وجود إصدار أحدث من Oxide. يعمل هذا التذكير على هاتفك فقط. لا يُرسَل أي شيء إلى أي مكان.', "Vous rappelle environ une fois par mois de chercher un Oxide plus récent. Ce rappel fonctionne uniquement sur votre téléphone. Rien n'est envoyé nulle part.", 'Erinnert Sie etwa einmal im Monat daran, nach einem neueren Oxide zu sehen. Diese Erinnerung funktioniert nur auf Ihrem Handy. Es wird nichts irgendwohin gesendet.', 'महीने में लगभग एक बार याद दिलाता है कि नया Oxide आया है या नहीं, यह देखें। यह रिमाइंडर सिर्फ़ आपके फ़ोन पर काम करता है। कहीं कुछ नहीं भेजा जाता।'],
  'Check for updates': ['Buscar actualizaciones', 'التحقق من التحديثات', 'Rechercher des mises à jour', 'Nach Updates suchen', 'अपडेट देखें'],
  'Opens Oxide in Google Play': ['Abre Oxide en Google Play', 'يفتح Oxide في Google Play', 'Ouvre Oxide dans Google Play', 'Öffnet Oxide in Google Play', 'Google Play में Oxide खोलता है'],
  'Time to check for an Oxide update': ['Es hora de buscar una actualización de Oxide', 'حان وقت التحقق من تحديث Oxide', "Il est temps de chercher une mise à jour d'Oxide", 'Zeit, nach einem Oxide-Update zu sehen', 'Oxide अपडेट देखने का समय हो गया है'],
  'Oxide gets security updates about once a month. Open Google Play to see if a newer version is ready for you.': ['Oxide recibe actualizaciones de seguridad una vez al mes, más o menos. Abre Google Play para ver si hay una versión más nueva lista para ti.', 'يحصل Oxide على تحديثات أمان مرة كل شهر تقريباً. افتح Google Play لترى إن كان إصدار أحدث جاهزاً لك.', "Oxide reçoit des mises à jour de sécurité environ une fois par mois. Ouvrez Google Play pour voir si une version plus récente est prête pour vous.", 'Oxide erhält etwa einmal im Monat Sicherheitsupdates. Öffnen Sie Google Play, um zu sehen, ob eine neuere Version für Sie bereitsteht.', 'Oxide को लगभग हर महीने सुरक्षा अपडेट मिलते हैं। Google Play खोलकर देखें कि आपके लिए नया संस्करण तैयार है या नहीं।'],
  'Update now': ['Actualizar ahora', 'التحديث الآن', 'Mettre à jour', 'Jetzt aktualisieren', 'अभी अपडेट करें'],
  'Remind me later': ['Recuérdame más tarde', 'ذكّرني لاحقاً', 'Me le rappeler plus tard', 'Später erinnern', 'बाद में याद दिलाएँ'],
  'Turn off reminders': ['Desactivar recordatorios', 'إيقاف التذكيرات', 'Désactiver les rappels', 'Erinnerungen ausschalten', 'रिमाइंडर बंद करें'],
  'Could not open Google Play.': ['No se pudo abrir Google Play.', 'تعذّر فتح Google Play.', "Impossible d'ouvrir Google Play.", 'Google Play konnte nicht geöffnet werden.', 'Google Play नहीं खुल सका।'],
  // Automatic Google Play update check + notification.
  'Automatic update notifications': ['Notificaciones automáticas de actualización', 'إشعارات التحديث التلقائية', 'Notifications automatiques de mise à jour', 'Automatische Update-Benachrichtigungen', 'स्वचालित अपडेट सूचनाएँ'],
  'Checks Google Play about once a day and notifies you when a newer Oxide is ready. Tap the notification to update inside Oxide.': ['Consulta Google Play una vez al día, más o menos, y te avisa cuando hay un Oxide más nuevo listo. Toca la notificación para actualizar dentro de Oxide.', 'يتحقق من Google Play مرة كل يوم تقريباً ويُعلمك عندما يكون إصدار أحدث من Oxide جاهزاً. اضغط الإشعار للتحديث داخل Oxide.', "Vérifie Google Play environ une fois par jour et vous prévient quand un Oxide plus récent est prêt. Touchez la notification pour mettre à jour dans Oxide.", 'Prüft etwa einmal täglich Google Play und benachrichtigt Sie, wenn ein neueres Oxide bereit ist. Tippen Sie auf die Benachrichtigung, um in Oxide zu aktualisieren.', 'लगभग हर दिन एक बार Google Play जाँचता है और नया Oxide तैयार होने पर आपको सूचित करता है। Oxide के अंदर अपडेट करने के लिए सूचना पर टैप करें।'],
  'Checks Google Play now': ['Consulta Google Play ahora', 'يتحقق من Google Play الآن', 'Vérifie Google Play maintenant', 'Prüft Google Play jetzt', 'अभी Google Play जाँचता है'],
  'Oxide update available': ['Actualización de Oxide disponible', 'يتوفر تحديث لـ Oxide', "Mise à jour d'Oxide disponible", 'Oxide-Update verfügbar', 'Oxide अपडेट उपलब्ध है'],
  'A newer version of Oxide is ready on Google Play. Update now and it downloads in the background while you keep browsing.': ['Hay una versión más nueva de Oxide lista en Google Play. Actualiza ahora y se descargará en segundo plano mientras sigues navegando.', 'إصدار أحدث من Oxide جاهز على Google Play. حدّث الآن وسيتم التنزيل في الخلفية بينما تواصل التصفح.', "Une version plus récente d'Oxide est prête sur Google Play. Mettez à jour maintenant : le téléchargement se fera en arrière-plan pendant que vous naviguez.", 'Eine neuere Version von Oxide ist bei Google Play bereit. Aktualisieren Sie jetzt – der Download läuft im Hintergrund, während Sie weiter surfen.', 'Oxide का नया संस्करण Google Play पर तैयार है। अभी अपडेट करें, यह पृष्ठभूमि में डाउनलोड होगा और आप ब्राउज़ करते रह सकते हैं।'],
  'Update downloaded': ['Actualización descargada', 'تم تنزيل التحديث', 'Mise à jour téléchargée', 'Update heruntergeladen', 'अपडेट डाउनलोड हो गया'],
  'The new version is downloaded. Restart Oxide to finish installing it.': ['La nueva versión está descargada. Reinicia Oxide para terminar de instalarla.', 'تم تنزيل الإصدار الجديد. أعد تشغيل Oxide لإنهاء تثبيته.', "La nouvelle version est téléchargée. Redémarrez Oxide pour terminer l'installation.", 'Die neue Version ist heruntergeladen. Starten Sie Oxide neu, um die Installation abzuschließen.', 'नया संस्करण डाउनलोड हो गया है। इंस्टॉल पूरा करने के लिए Oxide फिर से शुरू करें।'],
  'Restart to install': ['Reiniciar para instalar', 'إعادة التشغيل للتثبيت', 'Redémarrer pour installer', 'Neu starten zum Installieren', 'इंस्टॉल के लिए फिर से शुरू करें'],
  'Oxide is up to date.': ['Oxide está actualizado.', 'Oxide محدّث.', "Oxide est à jour.", 'Oxide ist auf dem neuesten Stand.', 'Oxide अपडेटेड है।'],
  'Downloading the Oxide update in the background.': ['Descargando la actualización de Oxide en segundo plano.', 'جارٍ تنزيل تحديث Oxide في الخلفية.', "Téléchargement de la mise à jour d'Oxide en arrière-plan.", 'Das Oxide-Update wird im Hintergrund heruntergeladen.', 'Oxide अपडेट पृष्ठभूमि में डाउनलोड हो रहा है।'],
  'The update could not be downloaded. Google Play will try again later.': ['No se pudo descargar la actualización. Google Play lo intentará de nuevo más tarde.', 'تعذّر تنزيل التحديث. سيحاول Google Play مرة أخرى لاحقاً.', "La mise à jour n'a pas pu être téléchargée. Google Play réessaiera plus tard.", 'Das Update konnte nicht heruntergeladen werden. Google Play versucht es später erneut.', 'अपडेट डाउनलोड नहीं हो सका। Google Play बाद में फिर कोशिश करेगा।'],
};
