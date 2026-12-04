# Localization glossary

Read in full before drafting. The `localize` skill parses two parts of this file: the **Never translated** table (first column) and each **Terms (<locale>)** section's tables (columns English, translation, notes). Everything else is guidance for the translator.

Drafts are marked needs review until a native speaker approves them through the review CSV.

## Never translated

First-party names stay as written in every language; inflect around them, never change them.

| Term | What it is (for translators; never shown in the UI) |
| --- | --- |
| MikeDirStat | The product name. |
| macOS | Apple's operating system. |
| APFS | Apple File System. |
| iCloud | Apple's cloud storage. |
| Mac | The computer ("this Mac"). |
| Time Machine | The macOS backup feature. |
| Safari | Apple's browser. |
| WinDirStat | The Windows app whose treemap style this app follows. |

Finder (the macOS file manager) stays "Finder" in French, German, Spanish and Japanese, as Apple writes it there; Simplified Chinese uses Apple's name 访达. Each language's Terms table lists it.

Also kept as-is: file extensions, file names and paths (such as System/Volumes/VM), the Unix command du, the names van Wijk and van de Wetering, and keyboard shortcut symbols (⌘N, ⇧⌘R, ⌘., Esc).

Names macOS itself shows are **translated the way Apple translates them** in that language, never invented: Full Disk Access, System Settings, Privacy & Security, System Integrity Protection, Quick Look, Trash, Applications, Desktop, Documents, Downloads, Mail, Messages. Each language's Terms table lists them.

## Register and style

- Tone matches the source: short, plain, friendly. Do not lengthen it.
- Formal address (vous, Sie, usted) unless a language section says otherwise.
- Sentence case for buttons, menus and headings in languages that use it.
- Placeholders are never altered; with two or more, use positional forms where the format has them.
- Ellipsis is the single character `…`, never three dots.
- Code stays code: text in backticks, option names (`--force`), file names, keys and URLs are copied unchanged.
- A developer's note on a string (its comment) outranks this file for that string.

## Typography

Machine-checked rules live in the skill's `typography.json` (fr, de, ja, zh-Hans and more); a repo adds or replaces a language's rules under `typography` in `localization.json`. Note any house exceptions here.

## Terms (fr)

French. Apple's macOS wording wherever macOS has a name for the thing.

| English | French | Notes |
| --- | --- | --- |
| scan (verb) | analyser | Never « scanner ». Button on the folder picker: « Analyser ». |
| scan (noun) | analyse | f. Menu title « Analyse ». « New Scan » = « Nouvelle analyse ». |
| Rescan | Réanalyser | Verb. |
| scanned | analysé | « Scanned folder » = « Dossier analysé ». |
| folder | dossier | m. |
| file | fichier | m. |
| volume | volume | m. |
| item | élément | m. Finder's word. |
| Items | Éléments | Column title. |
| package | paquet | m. An app or bundle shown as one file. |
| symbolic link | lien symbolique | m. |
| hard link | lien physique | m. |
| APFS clone | clone APFS | m. |
| treemap | carte proportionnelle | f. Unsure: the reviewer may prefer « treemap ». Use it everywhere. |
| tree | arborescence | f. The folder tree pane. |
| tile | tuile | f. One rectangle of the treemap. |
| path bar | barre de chemin | f. |
| Trash | Corbeille | Capital C as in Finder: « la Corbeille ». |
| Move to Trash | Placer dans la Corbeille | Finder's wording. |
| Put back | remettre | « Remis » for the note after Undo. |
| Undo | Annuler | |
| Redo | Rétablir | |
| Quit | Quitter | |
| Full Disk Access | Accès complet au disque | Apple's name. |
| System Settings | Réglages Système | Apple's name. |
| Privacy & Security | Confidentialité et sécurité | Apple's name. |
| System Integrity Protection | Protection de l’intégrité du système | Apple's name. |
| Quick Look | Coup d’œil | Apple's name. With a name: « Coup d’œil sur %@ ». |
| Reveal in Finder | Afficher dans le Finder | |
| Finder | Finder | Unchanged. Apple keeps the name in Latin letters here. |
| Copy Path | Copier le chemin | |
| Applications | Applications | The folder: « le dossier Applications ». |
| Desktop | Bureau | |
| Documents | Documents | |
| Downloads | Téléchargements | |
| Mail, Messages | Mail, Messages | Apple app names in French. |
| startup disk | disque de démarrage | |
| disk image | image disque | f. |
| eject | éjecter | |
| network volume | volume réseau | |
| share (network) | partage | m. |
| read-only | en lecture seule | |
| size | taille | f. Column « Taille ». |
| on disk | sur le disque | Space actually used. |
| logical size | taille logique | |
| allocated | alloué | |
| lower bound | minimum | « Marked sizes are lower bounds » = « Les tailles marquées sont des minimums ». |
| bytes | octets | « Zero bytes » = « Zéro octet ». |
| KB, MB, GB, TB, PB, EB | ko, Mo, Go, To, Po, Eo | As macOS shows them. |
| KiB, MiB, GiB, TiB, PiB, EiB | Kio, Mio, Gio, Tio, Pio, Eio | IEC labels in French. |
| Modified | Modification | Column title (date de modification). |
| Extension | Extension | |
| Zoom In / Zoom Out | Zoom avant / Zoom arrière | |
| Settings | Réglages | |
| lighting | éclairage | Flat = « Plat », Strong = « Fort ». |
| Incomplete | Incomplet | |
| only in iCloud | uniquement dans iCloud | « not downloaded » = « non téléchargé ». |
| permission | autorisation | |
| Grant Access | Autoriser l’accès | |

Typography and register: vous; infinitive for buttons and menu items; « guillemets » with a narrow no-break space (U+202F) inside them and before ; : ! ?; sentence case (only the first word capitalised); apostrophe ’; a narrow no-break space (U+202F) between a number and % or a unit, so the percent pattern is « %@ %% » and « <%@ » stays. The quoted-name pattern “%@” becomes « %@ » with U+202F inside.

## Terms (de)

German. Apple's macOS wording wherever macOS has a name for the thing.

| English | German | Notes |
| --- | --- | --- |
| scan (verb) | scannen | Button on the folder picker: „Scannen“. |
| scan (noun) | Scan | m. Menu title „Scan“. „New Scan“ = „Neuer Scan“. |
| Rescan | Erneut scannen | |
| scanned | gescannt | „Scanned folder“ = „Gescannter Ordner“. |
| folder | Ordner | m. |
| file | Datei | f. |
| volume | Volume | n., plural „Volumes“. |
| item | Objekt | n. Finder's word; plural „Objekte“. |
| Items | Objekte | Column title. |
| package | Paket | n. |
| symbolic link | symbolischer Link | m. |
| hard link | Hardlink | m., plural „Hardlinks“. |
| APFS clone | APFS-Klon | m. |
| treemap | Treemap | f. |
| tree | Baum | m. Context: „Ordnerbaum“ where „Baum“ alone is unclear. |
| tile | Kachel | f. |
| path bar | Pfadleiste | f. |
| Trash | Papierkorb | m. |
| Move to Trash | In den Papierkorb legen | Finder's wording. |
| Put back | zurücklegen | Finder's wording. |
| Undo | Widerrufen | Apple's wording. |
| Redo | Wiederholen | Apple's wording. |
| Quit | Beenden | |
| Full Disk Access | Festplattenvollzugriff | Apple's name. |
| System Settings | Systemeinstellungen | Apple's name. |
| Privacy & Security | Datenschutz & Sicherheit | Apple's name. |
| System Integrity Protection | Systemintegritätsschutz | Apple's name. |
| Quick Look | Übersicht | Apple's name. With a name: „Übersicht von %@“. |
| Reveal in Finder | Im Finder zeigen | |
| Finder | Finder | Unchanged. Apple keeps the name in Latin letters here. |
| Copy Path | Pfad kopieren | |
| Applications | Programme | The folder: „Ordner ‚Programme‘“ or „Programmordner“. |
| Desktop | Schreibtisch | |
| Documents | Dokumente | |
| Downloads | Downloads | |
| Mail, Messages | Mail, Nachrichten | Apple app names in German. |
| startup disk | Startvolume | n. |
| disk image | Image | n. „Disk-Image“ on first mention in a sentence. |
| eject | auswerfen | |
| network volume | Netzwerkvolume | n. |
| share (network) | Freigabe | f. |
| read-only | schreibgeschützt | |
| size | Größe | f. |
| on disk | auf dem Volume | As Finder's Info window says. |
| logical size | logische Größe | |
| allocated | belegt | |
| lower bound | Mindestwert | m. „Marked sizes are lower bounds“ = „Markierte Größen sind Mindestwerte“. |
| bytes | Byte | Singular and plural „Byte“. „Zero bytes“ = „0 Byte“. |
| KB, MB, GB, TB, PB, EB | KB, MB, GB, TB, PB, EB | Unchanged. |
| KiB, MiB, GiB, TiB, PiB, EiB | KiB, MiB, GiB, TiB, PiB, EiB | Unchanged. |
| Modified | Geändert | Column title. |
| Extension | Erweiterung | f. |
| Zoom In / Zoom Out | Vergrößern / Verkleinern | |
| Settings | Einstellungen | |
| lighting | Beleuchtung | Flat = „Flach“, Strong = „Stark“. |
| Incomplete | Unvollständig | |
| only in iCloud | nur in iCloud | „not downloaded“ = „nicht geladen“. |
| permission | Zugriffsrecht | n. |
| Grant Access | Zugriff erlauben | |

Typography and register: Sie; infinitive for buttons and menu items; „Anführungszeichen“ (the quoted-name pattern “%@” becomes „%@“); no space before punctuation; a spaced en dash, never an em dash; a no-break space (U+00A0) between a number and % or a unit, so the percent pattern is „%@ %%“ with U+00A0; ’ never '.

## Terms (es)

Spanish for Latin America (es-419), formal address (usted), as macOS ships it there. Apple's es-419 wording wherever macOS has a name for the thing. Decided 2026-12-03 for all the owner's products.

| English | Spanish | Notes |
| --- | --- | --- |
| scan (verb) | analizar | Never «escanear». Button on the folder picker: «Analizar». |
| scan (noun) | análisis | m. Menu title «Análisis». «New Scan» = «Nuevo análisis». |
| Rescan | Volver a analizar | |
| scanned | analizado | «Scanned folder» = «Carpeta analizada». |
| folder | carpeta | f. |
| file | archivo | m. |
| volume | volumen | m., plural «volúmenes». |
| item | elemento | m., plural «elementos». Finder's word. |
| Items | Elementos | Column title. |
| package | paquete | m. |
| symbolic link | enlace simbólico | m. |
| hard link | enlace duro | m. |
| APFS clone | clon APFS | m. |
| treemap | mapa de árbol | m. |
| tree | árbol | m. The folder tree pane. |
| tile | recuadro | m. One rectangle of the treemap. |
| path bar | barra de ruta | f. |
| Trash | papelera | Lowercase in running text as macOS writes it: «la papelera». |
| Move to Trash | Mover a la papelera | Finder's wording. |
| Put back | devolver | Note after Undo: «Se devolvió …». |
| Undo | Deshacer | |
| Redo | Rehacer | |
| Quit | Salir | |
| Full Disk Access | Acceso total al disco | Apple's name. |
| System Settings | Configuración del Sistema | Apple's name. |
| Privacy & Security | Privacidad y seguridad | Apple's name. |
| System Integrity Protection | Protección de la integridad del sistema | Apple's name. |
| Quick Look | Vista rápida | Apple's name. With a name: «Vista rápida de %@». |
| Finder | Finder | Unchanged, with no article: «en Finder». |
| Reveal in Finder | Mostrar en Finder | |
| this Mac | esta Mac | Feminine: «esta Mac», «en esta Mac». |
| Copy Path | Copiar ruta | |
| Applications | Aplicaciones | The folder: «la carpeta Aplicaciones». |
| Desktop | Escritorio | |
| Documents | Documentos | |
| Downloads | Descargas | |
| Mail, Messages | Mail, Mensajes | Apple app names in Spanish. |
| startup disk | disco de arranque | |
| disk image | imagen de disco | f. |
| eject | expulsar | |
| network volume | volumen de red | |
| share (network) | recurso compartido | m. |
| read-only | de solo lectura | |
| size | tamaño | m. |
| on disk | en el disco | Space actually used. |
| logical size | tamaño lógico | |
| allocated | asignado | |
| lower bound | mínimo | «Marked sizes are lower bounds» = «Los tamaños marcados son mínimos». |
| bytes | bytes | «Zero bytes» = «Cero bytes». |
| KB, MB, GB, TB, PB, EB | KB, MB, GB, TB, PB, EB | Unchanged. |
| KiB, MiB, GiB, TiB, PiB, EiB | KiB, MiB, GiB, TiB, PiB, EiB | Unchanged. |
| Modified | Modificación | Column title (fecha de modificación). |
| Extension | Extensión | |
| Zoom In / Zoom Out | Acercar / Alejar | |
| just now | justo ahora | |
| Settings | Configuración | |
| lighting | iluminación | Flat = «Plana», Strong = «Intensa». |
| Incomplete | Incompleto | |
| only in iCloud | solo en iCloud | «not downloaded» = «sin descargar». |
| permission | permiso | |
| Grant Access | Dar acceso | |

Typography and register: usted (never tú, never vosotros): imperatives «elija», «haga clic», «salga», possessive «su», pronoun «le»; infinitive for buttons and menu items; opening ¿ and ¡; curly “ ” quotes for item names (the quoted-name pattern stays “%@”); sentence case; Latin American usage: simple past, not the present perfect («No se pudo abrir», «Se movió», never «No se ha podido», «Se ha movido»); «elemento», never «ítem»; no space between a number and %, so the percent pattern is «%@%%»; «solo» without accent; thousands with a comma as in the source («1,024 bytes»); «Retorno» for the Return key.

## Terms (ja)

Japanese. Apple's macOS wording wherever macOS has a name for the thing.

| English | Japanese | Notes |
| --- | --- | --- |
| scan (verb) | スキャン | Button and menu items end in a noun or dictionary form: 「スキャン」「再スキャン」. |
| scan (noun) | スキャン | Menu title 「スキャン」. 「New Scan」 = 「新規スキャン」. |
| Rescan | 再スキャン | |
| scanned | スキャン済み | 「Scanned folder」 = 「スキャンしたフォルダ」. |
| folder | フォルダ | No long vowel mark, as macOS writes it. |
| file | ファイル | |
| volume | ボリューム | |
| item | 項目 | Finder's word. |
| Items | 項目数 | Column title. |
| package | パッケージ | |
| symbolic link | シンボリックリンク | |
| hard link | ハードリンク | |
| APFS clone | APFSクローン | |
| treemap | ツリーマップ | |
| tree | ツリー | The folder tree pane. |
| tile | タイル | |
| path bar | パスバー | |
| Trash | ゴミ箱 | |
| Move to Trash | ゴミ箱に入れる | Finder's wording. |
| Put back | 戻す | Finder's wording. |
| Undo | 取り消す | |
| Redo | やり直す | |
| Quit | 終了 | |
| Full Disk Access | フルディスクアクセス | Apple's name. |
| System Settings | システム設定 | Apple's name. |
| Privacy & Security | プライバシーとセキュリティ | Apple's name. |
| System Integrity Protection | システム整合性保護 | Apple's name. |
| Quick Look | クイックルック | Apple's name. With a name: 「%@をクイックルック」. |
| Reveal in Finder | Finderに表示 | |
| Finder | Finder | Unchanged. Apple keeps the name in Latin letters here. |
| Copy Path | パスをコピー | |
| Applications | アプリケーション | The folder: 「アプリケーション」フォルダ. |
| Desktop | デスクトップ | |
| Documents | 書類 | |
| Downloads | ダウンロード | |
| Mail, Messages | メール、メッセージ | Apple app names in Japanese. |
| startup disk | 起動ディスク | |
| disk image | ディスクイメージ | |
| eject | 取り出す | |
| network volume | ネットワークボリューム | |
| share (network) | 共有ボリューム | |
| read-only | 読み出し専用 | |
| size | サイズ | |
| on disk | ディスク上 | Space actually used: 「ディスク上のサイズ」. |
| logical size | 論理サイズ | |
| allocated | 割り当て | |
| lower bound | 下限 | 「Marked sizes are lower bounds」 = 「マークの付いたサイズは下限値です」. |
| bytes | バイト | 「Zero bytes」 = 「0バイト」. |
| KB, MB, GB, TB, PB, EB | KB, MB, GB, TB, PB, EB | Unchanged. |
| KiB, MiB, GiB, TiB, PiB, EiB | KiB, MiB, GiB, TiB, PiB, EiB | Unchanged. |
| Modified | 変更日 | Column title. |
| Extension | 拡張子 | |
| Zoom In / Zoom Out | 拡大 / 縮小 | |
| Settings | 設定 | |
| lighting | 陰影 | Flat = 「フラット」, Strong = 「強」. |
| Incomplete | 未完了 | |
| only in iCloud | iCloudにのみ保存 | 「not downloaded」 = 「未ダウンロード」. |
| permission | アクセス権 | |
| Grant Access | アクセスを許可 | |

Typography and register: です・ます polite form in sentences, no honorific excess; noun or dictionary form with no trailing 。 on buttons, menus, labels and column titles; full-width punctuation 、。！？： and 「 」 quotes (the quoted-name pattern “%@” becomes 「%@」); no space between Japanese and Latin letters or numbers (Finderに表示, このMac); a half-width space between a number and its unit (1.5 GB) but none before バイト or 項目 (512バイト, 12項目); katakana for established loanwords; percent pattern stays %@%%. Counts take no plural: give only the `other` form.

## Terms (zh-Hans)

Chinese (Simplified). Apple's macOS wording wherever macOS has a name for the thing.

| English | Chinese (Simplified) | Notes |
| --- | --- | --- |
| scan (verb) | 扫描 | |
| scan (noun) | 扫描 | Menu title “扫描”. “New Scan” = “新建扫描”. |
| Rescan | 重新扫描 | |
| scanned | 已扫描 | “Scanned folder” = “已扫描的文件夹”. |
| folder | 文件夹 | |
| file | 文件 | |
| volume | 宗卷 | Apple's word. |
| item | 项目 | Measure: “12 个项目”. |
| Items | 项目数 | Column title. |
| package | 软件包 | An app or bundle shown as one file. |
| symbolic link | 符号链接 | |
| hard link | 硬链接 | |
| APFS clone | APFS 克隆 | |
| treemap | 矩形树图 | |
| tree | 目录树 | The folder tree pane. |
| tile | 色块 | One rectangle of the treemap. |
| path bar | 路径栏 | |
| Trash | 废纸篓 | Apple's name. |
| Move to Trash | 移到废纸篓 | Finder's wording. |
| Put back | 放回原处 | Finder's wording. |
| Undo | 撤销 | |
| Redo | 重做 | |
| Quit | 退出 | |
| Full Disk Access | 完全磁盘访问权限 | Apple's name. |
| System Settings | 系统设置 | Apple's name. |
| Privacy & Security | 隐私与安全性 | Apple's name. |
| System Integrity Protection | 系统完整性保护 | Apple's name. |
| Quick Look | 快速查看 | Apple's name. With a name: “快速查看%@”. |
| Finder | 访达 | Apple's name. |
| Reveal in Finder | 在访达中显示 | |
| Copy Path | 拷贝路径 | Apple uses 拷贝 for Copy. |
| Applications | 应用程序 | The folder: “应用程序”文件夹. |
| Desktop | 桌面 | |
| Documents | 文稿 | |
| Downloads | 下载 | |
| Mail, Messages | 邮件、信息 | Apple app names in Chinese. |
| startup disk | 启动磁盘 | |
| disk image | 磁盘映像 | |
| eject | 推出 | Apple's word. |
| network volume | 网络宗卷 | |
| share (network) | 共享宗卷 | |
| read-only | 只读 | |
| size | 大小 | |
| on disk | 磁盘占用 | Space actually used. |
| logical size | 逻辑大小 | |
| allocated | 已分配 | |
| lower bound | 下限 | “Marked sizes are lower bounds” = “带标记的大小为下限值”. |
| bytes | 字节 | “Zero bytes” = “0 字节”. |
| KB, MB, GB, TB, PB, EB | KB, MB, GB, TB, PB, EB | Unchanged. |
| KiB, MiB, GiB, TiB, PiB, EiB | KiB, MiB, GiB, TiB, PiB, EiB | Unchanged. |
| Modified | 修改日期 | Column title. |
| Extension | 扩展名 | |
| Zoom In / Zoom Out | 放大 / 缩小 | |
| Settings | 设置 | |
| lighting | 光照 | Flat = “平面”, Strong = “强”. |
| Incomplete | 未完成 | |
| only in iCloud | 仅存储在 iCloud 中 | “not downloaded” = “未下载”. |
| permission | 权限 | |
| Grant Access | 授予访问权限 | |

Typography and register: 你 (not 您), as current macOS does; full-width punctuation ，。！？：；and “ ” quotes (the quoted-name pattern stays “%@”); no 。 on buttons, menus, labels and column titles; a space between Chinese and Latin words or numbers (这台 Mac, 12 个项目, 1.5 GB; no spaces around 访达 or other Chinese names), none next to full-width punctuation or a placeholder that holds a quoted name; percent pattern stays %@%%. Counts take no plural: give only the `other` form.
