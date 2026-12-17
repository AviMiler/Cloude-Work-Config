# Claude Work Config

הגדרות Claude Code למחשב העבודה (לא למחשב הפרטי).

## מגבלות הסביבה
| מגבלה | איך זה מטופל |
|---|---|
| אין אינטרנט – רשת פנימית בלבד | `WebFetch`/`WebSearch` חסומים; `curl`/`wget`/`git clone` דורשים אישור; תעבורה לא-חיונית (עדכונים אוטומטיים, טלמטריה) כבויה |
| לא מתקינים ספריות אלא אם אין ברירה | כל פקודת התקנה (npm/pip/nuget/choco/winget...) דורשת אישור, ו-`CLAUDE.md` מחייב לבדוק חלופות ולשאול לפני הוספת תלות |

## מבנה
```
user/
  CLAUDE.md      -> ~/.claude/CLAUDE.md      (הנחיות שחלות על כל הפרויקטים)
  settings.json  -> ~/.claude/settings.json  (הרשאות ומשתני סביבה)
  skills/        -> ~/.claude/skills/        (סקילים)
  hooks/         -> ~/.claude/hooks/         (hook בדיקת build בסוף כל תור)
  templates/     -> ~/.claude/templates/     (תבנית CLAUDE.md לפרויקט)
tests/           (בדיקות Pester ו-PSScriptAnalyzer לפיתוח בלבד; לא מועתקות למחשב העבודה)
spec.md          (דרישות הפרויקט והסקילים)
```

## סקילים
| סקיל | מה עושה |
|---|---|
| `sql-access` | קריאה בלבד מ-SQL Server של הפרויקט מ-PowerShell: רשימת טבלאות ועמודות, רשימת פרוצדורות וקריאת הקוד שלהן, ושאילתת SELECT. את מחרוזת החיבור הסוכן מחפש ב-`appsettings.Development.json` (מקטע `ConnectionStrings`) כהצעה בלבד, ואם לא נמצאה הוא שואל אותך ולא יוצר קובץ. מודול קטן `scripts/Sql.psm1` |
| `project-map` | יצירת `PROJECT_MAP.md` – מפה קצרה של הפרויקט לסוכן |
| `microservices-logging-placement` | איפה, באיזו רמה ומה לרשום בלוגים במיקרו-שירותים |
| `agent-orchestration` | חובה בכל משימה: הסשן הראשי רק מנהל – מפרק כל בקשה לשלבים, כל שלב סוכן נפרד, סוכנים בלתי תלויים רצים במקביל בגלים, כל שינוי נבדק על ידי סוכן בודק חדש. נטען אוטומטית ומחויב גם מ-`CLAUDE.md` (סעיף 5) |
| `tfs-core` | הליבה המשותפת של סקילי ה-TFS: מודול `scripts/Tfs.psm1` (קונפיגורציה, `Invoke-Tfs`, `Test-TfsSetup`, פונקציות עזר), כללי הבטיחות ופתרון תקלות. נדרש לכל שאר סקילי ה-TFS |
| `tfs-boards` | Boards ב-TFS: פריטי עבודה, שאילתות WIQL, עץ פריטים, ויצירה/עדכון של פריטים עם הרצת ניסיון (dry-run) לפני כתיבה. מודול `scripts/Boards.psm1` (משתמש ב-`Tfs.psm1` של `tfs-core`) |
| `tfs-git` | Git ב-TFS: חיפוש ריפוזיטוריז, Pull Requests ו-commits (קריאה בלבד). מודול `scripts/Git.psm1` (משתמש ב-`Tfs.psm1` של `tfs-core`) |
| `tfs-builds` | Builds, Releases וגרסאות שפורסמו, Library ו-agent pools, Test Plans ו-Feeds (קריאה בלבד). מודול `scripts/Builds.psm1` (משתמש ב-`Tfs.psm1` של `tfs-core`) |
| `tfs-wiki` | חיפוש וקריאה בוויקי של ה-TFS (בעברית) מתוך אינדקס מקומי: מתאים קידומות (ו/ה/ב/כ/ל/מ/ש), אותיות סופיות, סיומות רבים/נקבה, ניקוד וגרש. כמה ניסוחים בקריאה אחת, קריאת דף לפי פרק. מודול `scripts/Wiki.psm1` (משתמש ב-`Tfs.psm1` של `tfs-core`) |
| `tfs-code-search` | שאלה על קוד בריפו Git ב-TFS: מקבל שם ריפו (או חלק ממנו) ושאלה, מוריד עותק מקומי של הענף כ-zip (רק כשיש commit חדש) לתיקייה `%LOCALAPPDATA%\ClaudeCodeSearch` (או `CodeCacheRoot` בקונפיגורציה המשותפת), ומחפש בו עם Grep/Glob/Read. עונה בעברית עם קבצים ושורות. מודול `scripts/Code.psm1` (משתמש ב-`Tfs.psm1` של `tfs-core`) |
| `tfs-wiki-index` | בנייה ורענון של האינדקס (רק דפים שהשתנו יורדים שוב) וקטלוג אופציונלי: סיכום ומילות מפתח לכל דף, נכתבים על ידי סוכנים במקביל |
| `outlook-access` | שליחה, קריאה וחיפוש מיילים דרך Outlook הקלאסי (COM) מ-PowerShell. הסקריפטים מצורפים ב-`scripts/` |

כל הסקילים מוגדרים **לא ליצור קבצים אם אפשר** – להריץ פקודות ישירות. סקריפטים נדרשים מגיעים מוכנים בתיקיית `scripts/` של הסקיל.

### עבודה במשימות קידוד
**תבנית פרויקט:** להעתיק את `~/.claude/templates/project-CLAUDE.md` לשורש הפרויקט בשם `CLAUDE.md` ולמלא את ה-`<...>` (פקודות build/test, איפה הדברים, דוגמאות להעתקה).

**Hook בדיקה בסוף כל תור (Stop):** `hooks/check-build.sh` בודק רק קבצים ששונו לפי `git status`. קבצי `.cs` – `dotnet build --no-restore` לפרויקט הקרוב; קבצי `ts/tsx/js/jsx` – `tsc --noEmit` ו-`eslint --quiet` מתוך `node_modules/.bin` של הפרויקט (בלי `npx`, בלי התקנות, בלי רשת). אם יש שגיאות הן מוחזרות ל-Claude (עד 30 שורות) והוא מתקן. אם חסר restore מודפסת הודעה "run dotnet restore first". הפקודה ב-`settings.json` מסירה CRLF מהסקריפט בזמן ההרצה, כך שהוא עובד גם אם הקובץ הועתק עם סיומות שורה של Windows.
- כיבוי זמני: `CLAUDE_SKIP_CHECK=1` (משתנה סביבה).
- דורש את בלוק `"hooks"` ב-`settings.json`. אם כבר קיים `settings.json` במחשב, למזג את הבלוק ידנית.

### פרטים למלא במחשב העבודה
פרטים ספציפיים של הארגון הוחלפו ב-placeholders. יש להחליף אותם אחרי ההעתקה:

| Placeholder | מה לשים | איפה |
|---|---|---|
| `<TFS_HOST>` | שם השרת של ה-TFS | רק `%USERPROFILE%\.claude\tfs-config.psd1` (תבנית: `user/tfs-config.template.psd1`) |
| `<COLLECTION>` | שם ה-collection (בדרך כלל `DefaultCollection`) | רק `%USERPROFILE%\.claude\tfs-config.psd1` |
| `<PROJECT>` | שם הפרויקט ב-TFS | רק `%USERPROFILE%\.claude\tfs-config.psd1` |
| `<N>` | גודל השרת (מספר repos / branches / definitions) – אופציונלי | `tfs-git/SKILL.md`, `tfs-builds/SKILL.md` |
| `<MY_MAIL>` | המייל שלי (נמען ברירת מחדל; לא חובה למלא, הסקריפט לוקח את הכתובת מפרופיל Outlook) | `outlook-access/SKILL.md`, `outlook-access/scripts/send-mail.ps1` |

### קובץ הקונפיגורציה המשותף של סקילי ה-TFS
כל סקילי ה-TFS (`tfs-core`, `tfs-boards`, `tfs-git`, `tfs-builds`, `tfs-wiki`, `tfs-wiki-index`, `tfs-code-search`) קוראים קובץ אחד: `%USERPROFILE%\.claude\tfs-config.psd1`. הוא **מחוץ** לתיקיות הסקילים, ולכן החלפה או עדכון של סקיל לא דורסים את כתובות השרת. ב-repo יש רק תבנית: `user/tfs-config.template.psd1`.
- שרת: `CollectionUrl`, `Project`, `TimeoutSec`.
- tfs-boards / tfs-git / tfs-builds: גודלי רשימות, זנב לוג, מצבים סגורים, מגבלות deployed וכו' (ב-`tfs-core` נמצאת הקריאה של הקובץ).
- tfs-wiki / tfs-wiki-index: `WikiIndexRoot` (ברירת מחדל `M:\ClaudeWikiIndex`).
- tfs-code-search: `CodeCacheRoot` (ריק = `%LOCALAPPDATA%\ClaudeCodeSearch`).

**מעבר ממיקום ישן:** אם יש עדיין `skills\tfs-access\scripts\tfs-config.psd1` (מהסקיל הישן) עם הערכים האמיתיים, להעביר אותו פעם אחת ל-`%USERPROFILE%\.claude\tfs-config.psd1` (המודול עדיין קורא את הישן, עם אזהרה, עד שמעבירים).

### הפעלה ראשונה של tfs-core
1. להעתיק את `%USERPROFILE%\.claude\tfs-config.template.psd1` ל-`%USERPROFILE%\.claude\tfs-config.psd1` ושם להחליף את שלוש ה-placeholders. אם שם הפרויקט בעברית, לשמור את הקובץ כ-UTF-8 **with BOM** (אחרת PowerShell 5.1 יקרא אותו שגוי).
2. להריץ ב-PowerShell:
```powershell
Import-Module "$env:USERPROFILE\.claude\skills\tfs-core\scripts\Tfs.psm1" -Force
Test-TfsSetup
```
הפלט קצר בכוונה: שלוש עמודות בלבד – Area, Result (PASS/FAIL/SKIP), Code – בלי שמות שרת, פרויקט או משתמש. אי אפשר להעתיק החוצה מהמחשב, לכן קוראים את הטבלה במחשב העבודה ומעבירים אליי במילים (למשל "Auth נכשל עם 401").
3. אם Windows חוסם את הקבצים שהועתקו (מסומנים כ"הורדו מהאינטרנט") או שהרצת `Import-Module` נחסמת גם עם `-ExecutionPolicy Bypass` שבעטיפה – להריץ `Unblock-File "$env:USERPROFILE\.claude\skills\tfs-core\scripts\*"`. לא משנים את ה-execution policy.

### התקנה של סקילי ה-TFS (פלאגין אחד: `tfs`)
- כל 7 סקילי ה-TFS (`tfs-core`, `tfs-boards`, `tfs-git`, `tfs-builds`, `tfs-wiki`, `tfs-wiki-index`, `tfs-code-search`) נמצאים בפלאגין אחד: `plugins/tfs/` (`.claude-plugin/plugin.json` + `skills/`). `tfs-core` חובה: כל השאר מוצאים אותו כתיקייה אחות ב-`skills/`.
- התקנה: להעתיק את התיקייה `plugins/tfs` למחשב (למשל `%USERPROFILE%\.claude\plugins-local\tfs`) ולהפעיל Claude Code עם `claude --plugin-dir "%USERPROFILE%\.claude\plugins-local\tfs"`, או להוסיף את ה-repo כ-marketplace (`.claude-plugin/marketplace.json`) ולהתקין `tfs@work-config`. שמות הסקילים יופיעו עם קידומת `tfs:` (למשל `tfs:tfs-wiki`).
- בפקודות ה-PowerShell בסקילים הנתיב הוא `${CLAUDE_PLUGIN_ROOT}\skills\<skill>\scripts\...` (Claude Code מחליף אותו בנתיב הפלאגין).
- קובץ הקונפיגורציה `%USERPROFILE%\.claude\tfs-config.psd1` נשאר מחוץ לפלאגין, ולכן עדכון הפלאגין לא דורס אותו.
- אם נשארו סקילי `tfs-*` ישנים ב-`%USERPROFILE%\.claude\skills\`, למחוק אותם.

### tfs-wiki ו-tfs-wiki-index
- דורש את `tfs-core` מותקן, ואת הקונפיגורציה המשותפת `%USERPROFILE%\.claude\tfs-config.psd1`.
- האינדקס משמש רק לחיפוש. הדפים והקבצים המצורפים (PDF, Word וכו') נקראים תמיד מהשרת.
- אינדקס משותף לצוות ב-`M:\ClaudeWikiIndex` (נוצר בבנייה הראשונה). אם כונן M לא מחובר מופיעה שגיאה "not reachable". `WikiIndexRoot` בקונפיגורציה המשותפת מפנה לתיקייה אחרת אם צריך. תיקייה לכל ויקי; מחיקה = מחיקת התיקייה.
- פעם ראשונה: לבקש "תבנה אינדקס לוויקי". כל הרצה מורידה עד 400 דפים ושומרת, וממשיכים עד ש-Pending=0. אחר כך הרענון אוטומטי (כשהאינדקס בן יותר מ-7 ימים) ומהיר.
- קטלוג (אופציונלי): "תבנה קטלוג לוויקי" – עדיף להתחיל מהפרקים שמחפשים בהם הכי הרבה.

### sql-access
הסקיל קורא רק. אין קובץ הגדרות ואין פרטי שרת ב-repo: `appsettings.Development.json` של הפרויקט (מקטע `ConnectionStrings`) הוא רק הצעה לאן לחפש את מחרוזת החיבור, לא קובץ שחייב להיות קיים. הסוכן מחפש בתת-התיקיות של הפרויקט, ואם אין קובץ או מחרוזת שמישה, או שיש כמה רשומות, הוא עוצר ושואל אותך. הוא אף פעם לא יוצר או עורך קובץ הגדרות.

## התקנה במחשב העבודה
**Windows (PowerShell):**
```powershell
New-Item -ItemType Directory -Force "$env:USERPROFILE\.claude" | Out-Null
Copy-Item user\CLAUDE.md     "$env:USERPROFILE\.claude\CLAUDE.md"
Copy-Item user\settings.json "$env:USERPROFILE\.claude\settings.json"
Copy-Item user\skills "$env:USERPROFILE\.claude\" -Recurse -Force
Copy-Item user\hooks "$env:USERPROFILE\.claude\" -Recurse -Force
Copy-Item user\templates "$env:USERPROFILE\.claude\" -Recurse -Force
```

**Linux / macOS:**
```bash
mkdir -p ~/.claude
cp user/CLAUDE.md user/settings.json ~/.claude/
cp -r user/skills user/hooks user/templates ~/.claude/
```

> אם כבר קיים `settings.json` במחשב (למשל עם הגדרות חיבור ל-API הפנימי), אל תדרוס אותו – מזג ידנית את `env`, `permissions` ו-`hooks`.
