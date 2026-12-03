# پل EPLAN Electric P8 2022 در imageToEplan

این Bridge دیگر یک برنامه مستقل در Desktop نیست؛ جزئی از مخزن `imageToEplan` است. اجرای عادی و پیشنهادی فقط از طریق `RUN.bat` در ریشه پروژه انجام می‌شود.

## مسئولیت Bridge

- گوش‌دادن فقط روی `127.0.0.1:8765`
- احراز هویت با Bearer token تصادفی
- اتصال به EPLAN Remote Client از طریق DLL نصب‌شده EPLAN P8 2022
- ثبت Add-in موجود در همین مخزن
- اجرای Routeهای ثابت و مجاز: ثبت Add-in، دریافت Templateها، اعتبارسنجی Job و ساخت پروژه
- نگه‌داشتن اجرای Actionهای عمومی دلخواه در وضعیت غیرفعال (اجرای Action دلخواه به‌طور کامل از Bridge حذف شده است)

## راه‌اندازی

از ریشه مخزن `RUN.bat` را اجرا کن. راه‌انداز اصلی: ۱) پوشه Bin EPLAN را پیدا یا از تو انتخاب می‌کند؛ ۲) در صورت بازنبودن EPLAN، آن را با متد رسمی `EplanRemoteClient.StartEplan(...)` از DLL نسخه نصب‌شده به‌عنوان Remote Server راه‌اندازی می‌کند؛ اگر EPLAN از قبل باز باشد ولی پورت Remoting فعال نباشد، از توقف امن خبر می‌دهد تا ابتدا کارها ذخیره و EPLAN بسته شود؛ ۳) Bridge را در `Bridge\bin` کامپایل می‌کند؛ ۴) Add-in را با DLLهای نصب واقعی EPLAN کامپایل می‌کند؛ ۵) تنظیمات محلی و Token را می‌سازد؛ ۶) Bridge را راه می‌اندازد و اتصال را بررسی می‌کند؛ ۷) Add-in همین Clone را ثبت می‌کند و Action قابلیت‌ها را آزمایش می‌کند؛ ۸) FastAPI را روی `127.0.0.1:8787` اجرا می‌کند.

## مسیرها

- سورس Bridge: `Bridge\src\Program.cs`
- سورس Add-in: `AddIn\src\EplanImageProjectAddin.cs`
- فایل اجرایی و تنظیمات خصوصی: `Bridge\bin\`
- لاگ Bridge: `Bridge\bin\bridge.log`
- پنل محلی: `http://127.0.0.1:8787/`

تنظیمات محرمانه در `Bridge\bin\bridge.config.json` است و توسط `.gitignore` از Git خارج می‌شود. API و Bridge را روی LAN یا اینترنت منتشر نکن.

## محدودیت مهندسی

Bridge به‌تنهایی عکس را به نقشه تبدیل نمی‌کند. API تصاویر را دریافت و Job می‌سازد؛ Add-in پروژه جدید `.elk/.edb` را از Template واقعی می‌سازد، اما فقط بر اساس مدل مهندسی JSON بازبینی‌شده. تشخیص خودکار مطمئن سمبل/تگ/توپولوژی از پیکسل و ایجاد اتصال واقعی Pin-to-Pin در Writer فعلی پیاده‌سازی نشده است. خط گرافیکی، اتصال الکتریکی نیست و مدل خالی Build نمی‌شود.

## تست مستقل اختیاری

بعد از اجرای `RUN.bat` می‌توانی از پوشه `Bridge` دستور زیر را اجرا کنی:

```cmd
powershell -NoProfile -ExecutionPolicy Bypass -File .\Test-Bridge.ps1
```
