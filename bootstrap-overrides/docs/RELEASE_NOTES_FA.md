# گزارش اصلاحات نسخهٔ یکپارچهٔ Image-to-EPLAN

این سند وضعیت سورس بستهٔ یکپارچه را ثبت می‌کند. تست‌های خودکار با Windows/EPLAN runtime test یکسان نیستند.

## اصلاحات انجام‌شده

- اعتبارسنجی Job و مدل مهندسی در FastAPI سخت‌گیرانه‌تر شده و نام اصلی/نام ذخیره‌شدهٔ هر تصویر را می‌پذیرد، اما تصویر خارج از همان Job را قبول نمی‌کند.
- نوشتن فایل‌های وضعیت Job به‌صورت اتمیک انجام می‌شود و عملیات حساس یک Job قفل دارند.
- محدودیت اندازهٔ تصویر، ابعاد پیکسلی، تعداد ورودی ZIP، اندازهٔ ZIP و مسیرهای خطرناک کنترل می‌شود.
- ارتباط API با Bridge به loopback و پورت/مسیرهای مجاز محدود شده و هویت پکیج در health پاسخ داده می‌شود.
- Bridge فقط endpointهای ثابت Image-to-Project را ارائه می‌دهد؛ اجرای Action دلخواه EPLAN در آن وجود ندارد.
- تجزیهٔ HTTP در Bridge سقف Header/Body دارد، Header تکراری و Transfer-Encoding را رد می‌کند و خطاهای ورودی را کنترل‌شده پاسخ می‌دهد.
- Add-in از Template واقعی EPLAN پروژهٔ جدید می‌سازد و صفحات Circuit، SymbolReference/Function، متن و خط گرافیکی تأییدشده را ایجاد می‌کند.
- مسیر اتصال native با DynamicConnectionLine و Generate.Connections اضافه شده است؛ مسیرهای اتصال با شناسه Function و اندیس دقیق پایه اعتبارسنجی می‌شوند.
- designationهای تأییدشدهٔ پایه‌ها با `Function.Properties.FUNC_CONNECTIONDESIGNATION[pinIndex + 1]` در property بومی EPLAN ذخیره می‌شوند؛ اندیس مدل صفرمبنای `Function.Pins` است و قبل از Build با فهرست واقعی Pinهای Variant تطبیق داده می‌شود.
- پیش‌بررسی Add-in، Variantهای واقعی SymbolLibrary و تعداد نقاط اتصال گرافیکی را قبل از ایجاد پروژهٔ خروجی بررسی می‌کند.
- گزارش فقط‌خواندنی پایه‌های منطقی `Function.Pins`، نام/Designation آن‌ها و نگاشت هر پایه به `SymbolConnPoint` سمبل `IEC_symbol/M3` اکنون داخل پاسخ Action موجود `EplanImageProjectCapabilities` قرار دارد؛ برای جلوگیری از مشکل ثبت Action دوم، endpoint تشخیصی نیز همین Action شناخته‌شده را فراخوانی می‌کند.
- کنترل راه‌انداز وجود `symbolPinCatalogMode` در Manifest را نیز الزامی می‌کند تا نسخهٔ Add-in قدیمی که گزارش پایه‌ها را در قابلیت‌ها ندارد، به‌عنوان نسخهٔ به‌روز پذیرفته نشود.
- نتیجهٔ Build تنها پس از ثبت موفق Action و مشاهدهٔ فایل `.elk` غیرخالی و پوشهٔ `.edb` اعلام می‌شود.
- Add-in ابتدا در مسیر staging ساخته می‌شود؛ جایگزینی DLL فقط پس از درخواست Unregister انجام می‌شود.
- راه‌انداز هویت Bridge/API و مسیر پردازهٔ EPLAN را بررسی می‌کند و به پردازه‌های نامرتبط دست نمی‌زند.
- پنل UI تنها وقتی Build را موفق اعلام می‌کند که نتیجهٔ قطعی Add-in و هر دو Artifact را دریافت کند.
- موتور محلی OpenCV در API اضافه شد: اعمال EXIF، CLAHE، آستانه‌گذاری تطبیقی، Hough line candidates، تقاطع‌های احتمالی، نواحی تصویری و پیش‌نمایش Clean/Overlay. OCR اختیاری از طریق Tesseract محلی اجرا می‌شود.
- Endpointهای احراز هویت‌شدهٔ Analyze/Analysis/Preview برای Job اضافه شدند؛ پردازش تصویر هیچ درخواست بیرونی ندارد، فایل model.json را تغییر نمی‌دهد و هیچ سمبل/اتصال تأییدشده تولید نمی‌کند.
- پنل محلی انتخاب صفحات برای پردازش را دارد؛ فیلد خالی همه صفحات و مقدار نمونه 17 فقط صفحه 17 را تحلیل می‌کند. OCR به‌صورت پیش‌فرض خاموش است.
- Add-in پیش از ایجاد سمبل در پروژه خروجی جدید، Masterdata.CompleteProject را اجرا می‌کند، کتابخانهٔ نماد را در صورت نیاز از System Master Data به همان پروژه کپی می‌کند و FunctionDefinition یک Function موقت را بررسی می‌کند. گزارش Build این دو وضعیت را ثبت می‌کند.
- برای ساخت Function از overload غیر Deprecated یعنی `Function.Create(Project, SymbolVariant)` استفاده می‌شود و سپس `Function.Page` روی صفحهٔ مقصد قرار می‌گیرد؛ overload قدیمی `Create(Page, SymbolVariant)` که در API 2.9 Deprecated است و ممکن است FunctionDefinition نامعتبر بسازد، دیگر فراخوانی نمی‌شود.
- RESTORE_SOURCE.bat برای حفظ قابلیت جدید، اکنون api/app/local_vision.py، api/requirements.txt و مستندات پردازش محلی را از bootstrap-overrides نیز بازیابی می‌کند؛ فایل ZIP بوت‌استرپ بدون تغییر مانده است.

## آزمون‌های قابل اجرا در این محیط

- `python -m pytest -q`: ۶۴ تست موفق، ۲ هشدار (GitHub Actions، اجرای 2026-12-05 پس از اصلاح مسیر گزارش M3).
- مرحلهٔ Parser رسمی PowerShell در GitHub Actions: موفق.
- استخراج و بررسی نحوی JavaScript پنل وب با `node --check`: موفق.
- فایل مدل JSON با Draft 2020-12 و تست‌های اتصال native: موفق.
- این آزمون‌ها جایگزین کامپایل C# با DLL واقعی یا اجرای EPLAN نیستند.

## موارد نیازمند آزمون روی ویندوز دارای EPLAN 2022

این محیط به Windows، .NET Framework `csc.exe` و DLLهای اختصاصی EPLAN دسترسی ندارد؛ بنابراین موارد زیر هنوز به‌عنوان آزمون موفق اعلام نمی‌شوند:

1. کامپایل واقعی `Bridge/src/Program.cs` و `AddIn/src/EplanImageProjectAddin.cs` با DLLهای نصب کاربر.
2. Register شدن Add-in و اجرای Actionهای Capabilities/Validate/Build در EPLAN 2022.
3. تولید و بازشدن پروژهٔ `.elk` و دیتابیس `.edb` در EPLAN.

## محدودیت‌های عملکردی شناخته‌شده

- موتور محلی فعلی شواهد هندسی و OCR اختیاری تولید می‌کند، اما آشکارساز آموزش‌دیدهٔ سمبل IEC، طبقه‌بندی نوع Function و بازسازی خودکار توپولوژی Pin-to-Pin هنوز وجود ندارد. خروجی تصویر فقط candidate است و ساخت مدل مهندسی به بازبینی و تأیید نیاز دارد.
- Writer مسیر native ایجاد DynamicConnectionLine، تولید اتصال‌ها و بررسی دو پایهٔ مورد انتظار را در سورس دارد؛ اما این مسیر هنوز در نصب واقعی EPLAN Electric P8 2022 کامپایل و اجرا نشده است و تا آن زمان runtime-verified محسوب نمی‌شود.
- تشخیص خودکار designation پایه‌ها از پیکسل‌های عکس هنوز در موتور محلی وجود ندارد؛ مدل می‌تواند مقدارهای تأییدشده را در property بومی EPLAN ذخیره کند.
- نگاشت گرافیکی پایه‌ها به شماره‌های منطقی ترمینال‌ها، ساخت کامل terminal strip/cable/article data و cross-reference چندصفحه‌ای هنوز کامل نیست.
- خروجی فعلی یک Draft مهندسی مبتنی بر مدل بازبینی‌شده است، نه تبدیل خودکار و کامل هر مجموعه عکس به نقشهٔ سیم‌کشی‌شده.
