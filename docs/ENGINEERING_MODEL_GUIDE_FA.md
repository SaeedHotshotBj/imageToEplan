# راهنمای استخراج مدل مهندسی از تصویر

این سند، قرارداد کاری تحلیل تصویر است. مدل خروجی باید از روی تصویر واقعی تهیه شود؛ داده حدسی را تأییدشده علامت نزن.


## استفاده از تحلیل محلی به‌عنوان شواهد

پنل Job می‌تواند با OpenCV تصویر را محلی تحلیل کند و قطعات خط، تقاطع‌های احتمالی، نواحی تصویری و OCR اختیاری را در فایل analysis.json ثبت کند. این داده‌ها فقط کاندیدا هستند و نباید مستقیماً به symbols، pinDesignations یا connections منتقل شوند.

- مختصات خروجی تحلیل تصویر بر حسب پیکسل تصویر اصلی است، نه mm صفحه EPLAN.
- خط متقاطع ممکن است اتصال الکتریکی نباشد.
- ناحیهٔ پیشنهادی هیچ هویت سمبلی مانند M3، K1 یا X1 ندارد.
- OCR فقط رشتهٔ پیشنهادی به همراه confidence و کادر پیکسلی می‌دهد.
- هیچ‌یک از این کاندیداها verified نیستند و model.json را تغییر نمی‌دهند.

مهندس باید با مشاهده تصویر اصلی و گزارش Overlay، سمبل واقعی و مختصات mm را تعیین کند؛ سپس pin catalog واقعی EPLAN را برای نگاشت پایه‌های منطقی بخواند. فقط بعد از این مراحل می‌توان اطلاعات بازبینی‌شده را در JSON مهندسی ثبت کرد.

## داده‌های هر صفحه

- شماره صفحه و عنوان/توضیحی که واقعاً در تصویر دیده می‌شود.
- شناسه یکتای صفحه‌ای، Library، Symbol، Variant، نوع/نام قابل نمایش و Device Tag هر Function.
- شماره ترمینال‌ها، رفرنس‌ها، تگ کابل، نام سیم، شماره سیم و متن‌ها به‌صورت داده‌های مجزا.
- برای هر Symbol، designation پایه‌های منطقی در `pinDesignations` با `pinIndex` صفرمبنای `Function.Pins`، مقدار `designation`، confidence و `verified=true`؛ Writer این مقدار را در property بومی `FUNC_CONNECTIONDESIGNATION[pinIndex + 1]` ثبت می‌کند.
- مکان هر Object با واحد mm، پس از تعیین محدوده صفحه و مقیاس واقعی؛ در صورت نیاز جهت Symbol با rotationDeg برابر 0، 90، 180 یا 270 درجه.
- نقاط ابتدا و انتهای خطوط گرافیکیِ غیرالکتریکی.
- اتصال الکتریکی Pin-to-Pin با شناسه دو Symbol و اندیس دقیق پایهٔ منطقی هر Function در `Function.Pins`، به‌همراه نگاشت `Pin.SymbolConnPoint` به نقطهٔ گرافیکی سمبل.

## Confidence و Verification

`confidence` ارزیابی خوانایی تشخیص است؛ `verified` یعنی متن/نوع/شناسه/مکان توسط بازبینی انسانی یا شواهد تصویری کافی تأیید شده است. confidence بالا به‌تنهایی جای verification را نمی‌گیرد.

برای هر مورد ناخوانا:
- مقدار را حدس نزن.
- `verified=false` بگذار.
- توضیح در `reviewNote` بده.
- به‌جای انتخاب دلخواه نوع Symbol، آن را unresolved نگه دار.

`pinDesignations` و `connections` دو کاربرد متفاوت دارند: اولی designation متنی/منطقی هر پایه را در Function ذخیره می‌کند؛ دومی سیم واقعی بین دو پایه ایجاد می‌کند. برای مثال، `pinDesignations: [{"pinIndex":0,"designation":"U","confidence":0.98,"verified":true}]` مقدار U را در property بومی EPLAN می‌نویسد. این designation نباید صرفاً از ترتیب ظاهری یا حدس ساخته شود.

## تفاوت خط گرافیکی و اتصال الکتریکی

`graphicsLines` فقط هندسه گرافیکی غیرالکتریکی هستند و Writer آن‌ها را به‌عنوان Line placement می‌سازد. `connections` مسیرهای واقعی بین پایه‌های منطقی Function را تعریف می‌کند. Writer از `Function.Pins[pinIndex]` استفاده می‌کند؛ `pinIndex` اندیس صفرمبنای پایهٔ منطقی است، نه اندیس نقطهٔ گرافیکی و نه شمارهٔ چاپ‌شدهٔ ترمینال. قبل از Build، هر پایه باید `Pin.SymbolConnPoint` داشته باشد. Writer مختصات انتهایی سیم را از `Pin.SymbolConnPoint.Location` محاسبه می‌کند، با `DynamicConnectionLine.Create(Page)` و `SetGraphics(PointD, PointD)` مسیر را می‌سازد، سپس `Generate.Connections(Project)` را اجرا می‌کند. پس از تولید، `Connection.StartPin` و `EndPin` باید به همان اندیس‌های منطقی و همان `SymbolConnPoint`های مورد انتظار اشاره کنند. این مسیر در کد پیاده‌سازی شده، اما هنوز اجرای واقعی آن با EPLAN 2022 روی سیستم مقصد لازم است.

ساختار اتصال:

```json
{
  "id": "wire-001",
  "from": { "symbolId": "motor-a", "pinIndex": 0 },
  "to": { "symbolId": "terminal-x1", "pinIndex": 2 },
  "waypoints": [{ "xMm": 120.0, "yMm": 80.0 }],
  "confidence": 0.97,
  "verified": true
}
```

`pinIndex` اندیس صفرمبنای `Function.Pins` است؛ این اندیس به پایهٔ منطقی Function اشاره می‌کند. در EPLAN هر `Pin` ممکن است از طریق `Pin.SymbolConnPoint` به یک نقطهٔ گرافیکی از سمبل نگاشت شود. Writer فقط پایه‌هایی را می‌پذیرد که این نگاشت را دارند و پس از تولید سیم، `Connection.StartPin`/`EndPin` و `StartSymbolConnPoint`/`EndSymbolConnPoint` را با همان پایه‌های درخواستی مقایسه می‌کند. `Name` پایه، designation واقعی `FUNC_CONNECTIONDESIGNATION` را می‌دهد و `Designation` مقدار designation داخلی Pin است؛ شمارهٔ چاپ‌شده روی تصویر باید مستقلاً با این اطلاعات تطبیق داده شود و صرفاً از روی ترتیب اندیس حدس زده نشود. `waypoints` فقط نقاط میانی مسیر بر حسب میلی‌متر نسبت به مبدأ صفحه هستند؛ شروع و پایان مسیر را Writer از `Pin.SymbolConnPoint.Location` می‌گیرد. هرگز خط تصویر اسکن‌شده را بدون شناسایی دو پایه واقعی به اتصال تبدیل نکن. برای هر مسیر، هر دو endpoint و مسیر سیم باید شواهد تصویری واضح داشته باشند.

## مختصات

مختصات باید در واحد mm، نسبت به مبدأ صفحه EPLAN باشند. ابعاد صفحه و ناحیه رسم باید از Frame/Template و مرجع صفحه برداشت شوند. ID هر Symbol باید در همان صفحه یکتا باشد تا connection بتواند به آن ارجاع دهد. برای صفحه مرجع تصویری، `sourceImageOnly=true` استفاده می‌شود؛ این حالت با Symbol/Text/Graphics/Connection برداری قابل ترکیب نیست. در مدل برداری، `sourceImageOnly` را حذف کن و `sourceFile` را فقط برای ردگیری تصویر نگه دار. مقادیر نمونه صفحه ۱۳ در فایل draft فقط مقدارهای اولیه نمایشی‌اند و قابل Build نیستند.

## نام‌گذاری

`deviceTag` باید در قالب مورد انتظار EPLAN باشد؛ برای مثال `-2M4`. متن قابل نمایش می‌تواند `2M4` باشد. برچسب‌های 2U4، 2V4 و غیره را بدون شواهد pin mapping به نقطه اتصال Function نسبت نده.
