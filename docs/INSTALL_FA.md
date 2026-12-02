# نصب پنل دوربین در بستهٔ EPLAN Image-to-Project

این مخزن شامل فایل رابط کاربری دوربین در مسیر `web/index.html` است. برای ساخت فایل ELK باید آن را همراه بک‌اند و EPLAN Add-in موجود در بستهٔ `EPLAN_ImageToProject_API` اجرا کنی؛ خود فایل HTML به‌تنهایی نمی‌تواند پروژه EPLAN بسازد.

## اتصال به API محلی

1. در ریشهٔ بستهٔ کامل API پوشهٔ `web` را بساز و فایل `index.html` این مخزن را در آن قرار بده.
2. در `api/app/main.py` بعد از تعریف `APP_DIR` این خطوط را اضافه کن:

```python
PACKAGE_DIR = APP_DIR.parent
WEB_UI_PATH = PACKAGE_DIR / "web" / "index.html"
```

3. این Route را قبل از یا بعد از Route سلامت API اضافه کن:

```python
@app.get("/", include_in_schema=False)
def control_panel():
    from fastapi.responses import FileResponse
    if not WEB_UI_PATH.is_file():
        raise HTTPException(status_code=503, detail=f"Control panel is missing: {WEB_UI_PATH}")
    return FileResponse(WEB_UI_PATH, media_type="text/html", headers={"Cache-Control": "no-store"})
```

4. در انتهای `Run-All.ps1` به‌جای بازکردن `/docs`، آدرس `http://127.0.0.1:8787/` را باز کن. Swagger همچنان در `/docs` باقی می‌ماند.
5. API را فقط روی `127.0.0.1` اجرا کن تا مجوز دوربین در مرورگر فعال باشد.

## گردش کار

- توکن را از `API_ACCESS.txt` وارد کن؛ در خود مرورگر ذخیرهٔ دائمی نمی‌شود.
- با دوربین عکس بگیر یا فایل‌های تصویری/`eplan.zip` را انتخاب کن.
- Job ایجاد کن و Template واقعی EPLAN را انتخاب کن.
- قالب JSON را دریافت کن؛ سپس مدل مهندسی واقعی را بر اساس تصاویر تکمیل و بازبینی کن.
- مدل را بارگذاری کن، اعتبارسنجی بگیر و در نهایت Build را اجرا کن.

## محدودیت

این نسخه عکس را خودکار به نقشهٔ مهندسی تفسیر نمی‌کند. مدل باید از مرحلهٔ بینایی/مهندسی و بازبینی انسانی عبور کند. Writer موجود صفحات Circuit، Function/SymbolReference، Text و خط‌های گرافیکی را ایجاد می‌کند؛ اما هنوز Connection واقعی Pin-to-Pin را نمی‌سازد. تا پیش از پیاده‌سازی و آزمون اتصال‌های native، آرایهٔ `connections` باید خالی بماند.
