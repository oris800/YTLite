# TubeGrab – מוריד סרטונים מיוטיוב ל-iPad (IPA לסיידלואד)

אפליקציית SwiftUI עצמאית (לא tweak, לא צריך IPA מפוענח של יוטיוב) שמורידה סרטונים באיכות הגבוהה ביותר שיש – עד 4K/8K – ומחברת וידאו ואודיו בלי קידוד מחדש, כך שאין איבוד איכות.

## הורדת ה-IPA
כל push לתיקייה `TubeGrab/` בונה IPA אוטומטית ב-GitHub Actions (על Mac):

- **Release קבוע:** `https://github.com/oris800/YTLite/releases/tag/tubegrab-latest`
- **קישור ישיר ל-IPA** (מתאים ל-"Install from URL" ב-ESign/Feather/AltStore):
  `https://github.com/oris800/YTLite/releases/download/tubegrab-latest/TubeGrab.ipa`
- או: לשונית **Actions › Build TubeGrab IPA › artifact `TubeGrab-ipa`**.

ה-IPA לא חתום – כלי הסיידלואד (Sideloadly / AltStore / SideStore / Feather / ESign / TrollStore) חותם אותו בהתקנה.

## מה יש באפליקציה
- הדבקת קישור (watch, youtu.be, Shorts, live, embed, music) וקבלת **כל האיכויות** עם גודל קובץ משוער.
- כפתור **"איכות הטובה ביותר"**: במכשירים עם פענוח AV1 (A17 Pro / M3 ומעלה) עד 4K/8K ב-AV1, אחרת H.264 עד 1080p60 (אפשר לשנות בהגדרות).
- בחירת **שפת אודיו** בסרטונים מדובבים, הורדת **אודיו בלבד** (M4A).
- הורדה מהירה: כל קובץ מחולק לחלקים של 10MB שיורדים במקביל (עוקף את ההאטה של יוטיוב), עם המשך אוטומטי אם החיבור נופל.
- **המשך הורדה ברקע** כשעוברים לאפליקציה אחרת.
- ספרייה עם נגן מובנה (PiP, AirPlay), שיתוף, שמירה לתמונות, ותיקייה גלויה ב**אפליקציית קבצים › ב-iPad שלי › TubeGrab**.
- קיצור דרך: `tubegrab://add?url=<קישור>` פותח את האפליקציה ישר עם הסרטון (אפשר לבנות Shortcut בגיליון השיתוף).

## איך זה עובד
- **חילוץ:** קריאה ל-InnerTube `/player` עם לקוחות שמחזירים קישורים ישירים בלי פענוח JS ובלי PO token (`visionos`, `ios_producer` – אותם ערכים כמו ב-yt-dlp 2026.11.23). כל הלקוחות נשאלים במקביל והפורמטים מאוחדים.
- **חיבור:** H.264 → AVFoundation passthrough (MP4 רגיל שגם אפליקציית התמונות מקבלת). AV1 → מיזוג ברמת ה-boxes של MP4 מקוטע (`MP4FragmentMerger`) – בלי קידוד, לכל codec.

## כשיוטיוב משנה משהו
הערכים של הלקוחות נמצאים ב-[`Resources/clients.json`](Resources/clients.json). האפליקציה מורידה את הקובץ הזה מענף `main` כל 12 שעות (או "עדכן עכשיו" בהגדרות). כלומר: מעדכנים את הקובץ ב-GitHub לפי `INNERTUBE_CLIENTS` ב-yt-dlp – והאפליקציה מתעדכנת **בלי לבנות IPA מחדש**.
> הקובץ המרוחק נטען מ-`main`, אז אחרי מיזוג הענף הזה ל-main העדכון האוטומטי יתחיל לעבוד (אפשר גם לשנות את הכתובת בהגדרות).

אם מופיעה הודעת "אמת שאתה לא בוט": בדרך כלל זה VPN / רשת חסומה – לעבור לסלולרי או לכבות VPN.

## פיתוח
- `project.yml` – XcodeGen. בנייה מקומית ב-Mac: `brew install xcodegen && cd TubeGrab && xcodegen generate && open TubeGrab.xcodeproj`.
- `Tools/run_linux_tests.sh` – בדיקות לליבה (פענוח קישורים, ניתוח תשובות, בחירת איכות, ה-muxer מול ffmpeg, ומנוע ההורדה מול שרת שמפיל חיבורים). רץ גם ב-CI.

> השתמש באפליקציה רק לתוכן שמותר לך להוריד (התוכן שלך, רישיון חופשי, או שימוש אישי היכן שהחוק מתיר). הורדה מיוטיוב עלולה להפר את תנאי השימוש שלו.
