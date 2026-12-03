# اتصال مستقیم ChatGPT به EPLAN Image-to-Project API

## وضعیت فعلی

- API محلی روی `127.0.0.1:8787` اجرا می‌شود.
- Bridge داخلی روی `127.0.0.1:8765` باقی می‌ماند.
- EPLAN Remote Client روی پورت داخلی خودش کار می‌کند.
- فقط API سطح بالا قابلیت انتشار از طریق HTTPS Tunnel را دارد؛ هرگز پورت Bridge یا Remote Client را منتشر نکنید.
- فایل `openapi_chatgpt_actions.yaml` قرارداد اولیه Action را دارد؛ مقدار `servers[0].url` عمداً placeholder است.

## چرا اتصال Tunnel لازم است؟

ChatGPT در فضای ابری اجرا می‌شود و نمی‌تواند آدرس `127.0.0.1` روی رایانه شما را ببیند. برای تماس مستقیم، باید یک HTTPS Tunnel احراز هویت‌شده از اینترنت به `127.0.0.1:8787` ایجاد شود. صرف اجرای `RUN.bat` این اتصال ابری را ایجاد نمی‌کند.

## الگوی امن اتصال

1. API را با `RUN.bat` اجرا کنید.
2. یک Tunnel HTTPS با احراز هویت و سیاست دسترسی مشخص، فقط به `127.0.0.1:8787` ایجاد کنید.
3. پورت `8765` و پورت Remoting EPLAN را به Tunnel متصل نکنید.
4. در فایل `docs/openapi_chatgpt_actions.yaml` مقدار placeholder در `servers[0].url` را با دامنه HTTPS واقعی Tunnel جایگزین کنید.
5. مشخصات OpenAPI را به‌عنوان Action در یک GPT/Integration مجاز وارد کنید و Authentication را روی Bearer تنظیم کنید.
6. مقدار Bearer را از `API_ACCESS.txt` بردارید. این token را در گفتگو، log یا فایل عمومی قرار ندهید.
7. ابتدا `GET /health` و سپس `GET /v1/eplan/capabilities` را امتحان کنید.

## مسیر پیشنهادی کار ChatGPT

وقتی کاربر تصاویر را در گفتگو قرار می‌دهد، مدل بینایی ChatGPT می‌تواند آن‌ها را تحلیل و مدل مهندسی JSON تهیه کند. Action سپس این توالی را فراخوانی می‌کند:

1. `GET /v1/eplan/capabilities` برای دریافت Templateهای نصب‌شده و قابلیت‌های Writer.
2. `POST /v1/jobs/from-model` برای ایجاد Job از مدل مهندسی؛ ارسال فایل تصویر از طریق Action لازم نیست. `sourceManifest` صرفاً نام فایل‌های مرجع را ثبت می‌کند و به معنی انتقال بایت‌های تصویر نیست.
3. `POST /v1/jobs/{job_id}/validate` برای اعتبارسنجی در API و EPLAN.
4. فقط در صورت تأیید کاربر و موفقیت اعتبارسنجی، `POST /v1/jobs/{job_id}/build`.
5. `GET /v1/jobs/{job_id}/result` برای دریافت مسیرهای `.elk` و `.edb`.

## محدودیت‌های Writer نسخه 0.1

Writer فعلی صفحات Circuit، سمبل/Function، Text و Graphic Line را می‌سازد. Connection واقعی بین پین‌ها، Terminal Strip، Cable، شماره‌گذاری سیم و Cross-reference هنوز پیاده‌سازی نشده‌اند. مدل دارای `connections` غیرخالی رد می‌شود. خطوط گرافیکی هرگز به‌عنوان اتصال الکتریکی تعبیر نمی‌شوند.

مدل‌هایی که Confidence/Verified آن‌ها کامل نیستند باید برای بازبینی باقی بمانند؛ Action نباید مقادیر یا topology را حدس بزند.
