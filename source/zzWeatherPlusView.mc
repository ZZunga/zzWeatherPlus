using Toybox.Activity;
using Toybox.Graphics;
using Toybox.Lang;
using Toybox.Math;
using Toybox.System;
using Toybox.Time;
using Toybox.WatchUi;

// zzWeatherPlus 데이터 필드.
//   바람(풍향 링 + 풍속) / 시간별 예보 / 일출·일몰 / 달 위상·밝기
// 칸 크기에 따라 1개(SINGLE) / 2개(DOUBLE) / 4개(QUAD) 패널을 그린다.
// 레이아웃 XML 없이 코드로 그린다 (zzCadence 와 같은 방식).
class zzWeatherPlusView extends WatchUi.DataField {

    hidden var mTwCache;
    hidden var mWxCache;
    hidden var mDirCache;

    hidden var mW = 0;
    hidden var mH = 0;
    hidden var mKind = Layout.SLOT_SINGLE;

    hidden var mModeOverride = null;   // 터치로 바꾼 표시 항목 (설정 변경 시 해제)
    hidden var mHeading = 0.0;         // 진행/나침반 방향 (도)
    hidden var mTick = 0;

    hidden var mSun = null;            // [일출초, 일몰초] or null
    hidden var mSunTick = -100000;
    hidden var mSunDay = -1;

    // 색 (onUpdate 마다 배경에 맞춰 갱신)
    // 1050 / 1060 (화면폭 480 이상). 그릴 때마다 묻지 않는다
    hidden var mBig = false;
    // 기기 야간 모드. 배경이 투명일 때 밝기를 정하는 데 쓴다.
    // 매 프레임 getDeviceSettings() 를 부르지 않고 앱의 onNightModeChanged 에서 갱신한다
    hidden var mNightMode = false;
    hidden var mBg = Graphics.COLOR_WHITE;
    hidden var mClearBg = Graphics.COLOR_WHITE;
    hidden var mFg = Graphics.COLOR_BLACK;
    hidden var mDim = Graphics.COLOR_DK_GRAY;
    hidden var mLine = Graphics.COLOR_LT_GRAY;
    hidden var mAccent = Graphics.COLOR_ORANGE;
    hidden var mDark = false;

    // wind.svg (Font Awesome location-arrow) 를 위쪽 방향으로 정규화한 꼭짓점
    // 끝(0,-1) / 오른날개(0.848,1) / 안쪽 홈(0,0.398) / 왼날개(-0.848,1)
    const NAV_X = [ 0.0, 0.848, 0.0,   -0.848 ];
    const NAV_Y = [ -1.0, 1.0,  0.398,  1.0   ];

    // 16방위 (바람이 불어오는 쪽, 진북 기준)
    const COMPASS16 = [ "N", "NNE", "NE", "ENE", "E", "ESE", "SE", "SSE",
                        "S", "SSW", "SW", "WSW", "W", "WNW", "NW", "NNW" ];
    const COMPASS16_KO = [ "북", "북북동", "북동", "동북동", "동", "동남동", "남동", "남남동",
                           "남", "남남서", "남서", "서남서", "서", "서북서", "북서", "북북서" ];

    function initialize() {
        DataField.initialize();
        readNightMode();
        mTwCache = new [Layout.TW_ALL];
        mWxCache = new [Layout.WX_N];
        mDirCache = new [Layout.DIR_N];
        // App.onStart 에서 이미 강제 저장했다. 여기선 그 사이 GPS 가 잡혔으면 갱신만.
        LocationStore.capture(false);
    }

    // ---- 이벤트 ---------------------------------------------------------

    function onSettingsChanged() {
        mModeOverride = null;
        mW = 0;              // 다음 onUpdate 에서 칸 분류 다시
        mSunTick = -100000;  // 시간 표시 형식이 바뀌었을 수 있음
    }

    function onTimerStop() {
        LocationStore.flush();
    }

    function onTimerReset() {
        LocationStore.flush();
        mModeOverride = null;
    }

    // 터치: 표시 항목 순환. 처리했으면 true.
    function nextMode() {
        var cfg = Config.read();
        if (!cfg.touch) {
            return false;
        }
        if (mKind == Layout.SLOT_DOUBLE) {
            // 2개 칸: 왼쪽이 항상 바람이므로 오른쪽은 예보 → 일출일몰 → 달만 순환
            var shown = rightMode(currentMode());
            mModeOverride = (shown >= Config.MODE_MOON) ? Config.MODE_FORECAST : shown + 1;
        } else {
            mModeOverride = (currentMode() + 1) % Config.NMODES;
        }
        WatchUi.requestUpdate();
        return true;
    }

    // 2개 칸 오른쪽에 실제로 보이는 항목 (설정이 바람이면 일출·일몰)
    hidden function rightMode(mode) {
        return (mode == Config.MODE_WIND) ? Config.MODE_SUN : mode;
    }

    hidden function currentMode() {
        return (mModeOverride != null) ? mModeOverride : Config.read().mode;
    }

    // 기기 야간 모드 읽기. 앱의 onNightModeChanged 에서 갱신하고,
    // 배경이 투명일 때는 (드문 경우) 그 자리에서도 한 번 읽는다
    hidden function readNightMode() {
        var ds = System.getDeviceSettings();
        mNightMode = (ds has :isNightModeEnabled) ? (ds.isNightModeEnabled == true) : false;
    }

    function onLayout(dc) {
        mW = dc.getWidth();
        mH = dc.getHeight();
        mKind = Layout.slotKind(mW, mH, Config.read().layout);
        mBig = (System.getDeviceSettings().screenWidth >= 480);
        warmRez();
    }

    // Rez 모듈은 처음 loadResource 할 때 초기화되는데, 폰트가 많아 그 초기화가 무겁다.
    // onUpdate 안쪽(drawValueStack -> capMain -> twFont)에서 처음 하면 스택이 넘친다.
    // 데이터 필드의 호출 스택은 아주 얕으므로 여기서 작은 폰트 하나로 미리 초기화한다.
    hidden function warmRez() {
        if (mTwCache[0] == null) {
            mTwCache[0] = WatchUi.loadResource(Rez.Fonts.Tw16);
            twFont(Layout.subTw());     // capMain 이 가장 자주 고르는 크기
        }
    }

    // ---- 데이터 (1Hz) -----------------------------------------------------

    function compute(info) {
        mTick++;
        var cfg = Config.read();

        var h = null;
        if (cfg.gpsHeading && (info has :track) && info.track != null) {
            h = info.track;
        } else if ((info has :currentHeading) && info.currentHeading != null) {
            h = info.currentHeading;
        }
        if (h != null) {
            mHeading = Math.toDegrees(h).toFloat();
        }

        // 1분마다 위치 갱신 (실제 저장은 1km 이동 또는 30분 경과 시에만)
        if (mTick % 60 == 1) {
            LocationStore.capture(false);
        }
    }

    hidden function sun() {
        var day = Time.today().value();
        if (day != mSunDay || mTick - mSunTick >= 300) {
            LocationStore.load();
            mSun = Astro.sunTimes(LocationStore.lat, LocationStore.lng);
            mSunDay = day;
            mSunTick = mTick;
        }
        return mSun;
    }

    // ---- 그리기 -----------------------------------------------------------

    function onUpdate(dc) {
        warmRez();
        var w = dc.getWidth();
        var h = dc.getHeight();
        if (w != mW || h != mH) {
            onLayout(dc);
        }
        setColors();

        dc.setColor(mClearBg, mClearBg);
        dc.clear();
        // 링/화살표/달 같은 도형 계단 현상 방지 (CIQ 기본값은 꺼짐)
        if (dc has :setAntiAlias) {
            dc.setAntiAlias(true);
        }

        var mode = currentMode();
        if (mKind == Layout.SLOT_QUAD) {
            var hw = w / 2;
            var hh = h / 2;
            drawPanel(dc, Config.MODE_WIND,     0,  0,  hw,     hh);
            drawPanel(dc, Config.MODE_FORECAST, hw, 0,  w - hw, hh);
            drawPanel(dc, Config.MODE_SUN,      0,  hh, hw,     h - hh);
            drawPanel(dc, Config.MODE_MOON,     hw, hh, w - hw, h - hh);
            dc.setColor(mLine, Graphics.COLOR_TRANSPARENT);
            dc.setPenWidth(1);
            dc.drawLine(hw, 4, hw, h - 4);
            dc.drawLine(4, hh, w - 4, hh);
        } else if (mKind == Layout.SLOT_DOUBLE) {
            var hw2 = w / 2;
            var right = rightMode(mode);
            drawPanel(dc, Config.MODE_WIND, 0, 0, hw2, h);
            drawPanel(dc, right, hw2, 0, w - hw2, h);
            dc.setColor(mLine, Graphics.COLOR_TRANSPARENT);
            dc.setPenWidth(1);
            dc.drawLine(hw2, 4, hw2, h - 4);
        } else {
            drawPanel(dc, mode, 0, 0, w, h);
        }
    }

    hidden function setColors() {
        // 배경색 (설정 bgMode) : 0 자동 / 1 검정·흰색 그대로
        var cfg = Config.read();
        var bg = getBackgroundColor();
        var soft = mBig && (cfg.bgMode != Config.BG_PLAIN);   // mBig = 1050 / 1060
        var sysClear = (bg == Graphics.COLOR_TRANSPARENT);   // 기기가 "투명"이라고 알려준 경우
        // 투명이면 배경색으로 주야를 알 수 없으니 기기 야간 모드를 본다
        if (sysClear) { readNightMode(); }
        mDark = (bg == Graphics.COLOR_BLACK) || (sysClear && mNightMode);
        if (mDark) {
            mBg = soft ? 0x17181D : Graphics.COLOR_BLACK;
            mFg = Graphics.COLOR_WHITE;
            mDim = Graphics.COLOR_LT_GRAY;
            mLine = Graphics.COLOR_DK_GRAY;
            mAccent = Graphics.COLOR_YELLOW;
        } else {
            // 밝은 배경은 1050/1060 도 순흰색이다. 전에 0xDCDCDC 로 칠했더니
            // 1050 사용자가 회색으로 보인다고 알려왔다 (어두운 쪽 0x17181D 만 실측값)
            mBg = Graphics.COLOR_WHITE;
            mFg = Graphics.COLOR_BLACK;
            mDim = Graphics.COLOR_DK_GRAY;
            mLine = Graphics.COLOR_LT_GRAY;
            mAccent = Graphics.COLOR_ORANGE;
        }
        // 늘 칠한다. 칠하지 않으면 앞 화면 글자가 안 지워져 겹쳐 보인다
        mClearBg = mBg;
    }

    hidden function drawPanel(dc, mode, x, y, w, h) {
        if (w < 20 || h < 16) {
            return;
        }
        switch (mode) {
            case Config.MODE_FORECAST: drawForecast(dc, x, y, w, h); break;
            case Config.MODE_SUN:      drawSun(dc, x, y, w, h);      break;
            case Config.MODE_MOON:     drawMoon(dc, x, y, w, h);     break;
            default:                   drawWind(dc, x, y, w, h);
        }
    }

    // ---- 바람 -------------------------------------------------------------
    //  [풍향 링 + 진행방향 화살표]  [풍속 / 단위]
    //  링의 구멍 = 바람이 불어 들어오는 쪽 ("구멍으로 바람이 들어온다").

    hidden function drawWind(dc, x, y, w, h) {
        var cfg = Config.read();
        var pad = padOf(w, h);
        var wind = WeatherData.currentWind();

        var d = min(h - 2 * pad, (w * 0.42).toNumber());
        var arcPen = max(3, (d * 0.15).toNumber());
        var r = (d - arcPen) / 2.0;
        var cx = x + pad + d / 2.0;
        var cy = y + h / 2.0;

        // 링 = 바람. 굵은 링에 "구멍"(약 30도)이 바람이 들어오는 쪽.
        // 링 색: 맞바람 빨강 / 옆바람 회색 / 뒷바람 파랑. 데이터 없으면 구멍 없는 흐린 링.
        var from = null;
        var dirCol = mDim;
        if (wind != null && wind[0] != null) {
            from = wind[0].toFloat();
            dirCol = relColor(norm360(from - mHeading));
        }

        dc.setPenWidth(arcPen);
        if (from != null) {
            var rel = norm360(from - mHeading);
            var shown = cfg.trackUp ? rel : from;
            var a = 90.0 - shown;                    // CIQ 각도: 3시=0, 반시계 +
            dc.setColor(dirCol, Graphics.COLOR_TRANSPARENT);
            dc.drawArc(cx, cy, r, Graphics.ARC_COUNTER_CLOCKWISE, a + 15, a + 345);
        } else {
            dc.setColor(mLine, Graphics.COLOR_TRANSPARENT);
            dc.drawCircle(cx, cy, r);
        }

        drawNavArrow(dc, cx, cy, r * 0.58, cfg.trackUp ? 0.0 : mHeading, mFg);

        // 풍속 / 단위
        var tx = x + pad + d + max(3, pad);
        var tw = x + w - pad - tx;
        if (tw < 14) {
            return;
        }
        var spd = "--";
        if (wind != null && wind[1] != null) {
            var v = wind[1] * cfg.unitFactor;
            spd = (v >= 10) ? v.format("%d") : v.format("%.1f");
        }
        // 풍향 글자는 따로 함수로 뺀다 — 여기서 계산하면 지역변수가 늘어
        // drawValueStack -> capMain -> twFont 안쪽에서 스택이 넘친다.
        var used = 0;
        if (from != null && cfg.dirLabel != Config.DIR_OFF) {
            used = drawDirLabel(dc, cfg, from, tx, tw, y, h, pad, dirCol);
        }
        // 풍속 덩어리는 칸 높이의 10% 만큼 위로 (아래 여백이 커 보였다)
        drawValueStack(dc, tx, y + used - (h * 10) / 100, tw, h - used, pad, spd, "0.0", 3, cfg.unitLabel, cfg.unitLabel.length() + 1, null);
    }

    // 풍속 위 한 줄에 풍향 (영문 NW / 한글 북서 / 각도 315°). 그린 높이를 돌려준다 (0 = 안 그림).
    hidden function drawDirLabel(dc, cfg, from, tx, tw, y, h, pad, color) {
        var deg = norm360(from);
        var ko = (cfg.dirLabel == Config.DIR_KO);
        var head;
        if (cfg.dirLabel == Config.DIR_DEG) {
            head = deg.toNumber().toString() + "°";
        } else {
            var i16 = (((deg + 11.25) / 22.5).toNumber()) % 16;   // 16방위
            head = ko ? COMPASS16_KO[i16] : COMPASS16[i16];
        }
        // 글자 크기는 칸 높이로만 정한다. 설정(영문·한글·각도)에 따라 바뀌지 않으므로
        // 풍향 줄 높이도, 그 아래 풍속·단위 크기도 늘 같다
        // 칸이 커도 풍속 숫자(= 다른 zz+ 앱 두번째 항목 크기)보다 크게는 안 쓴다
        var maxCap = min(((h - 2 * pad) * 0.3).toNumber(), Layout.TW_CAP[Layout.subTw()]);
        var hi = Layout.fitDir(99999, maxCap, 1, false);   // 폭은 보지 않는다
        if (hi < 0) {
            return 0;
        }
        var cap = Layout.DIR_CAP[hi];
        // 칸 위에 너무 붙지 않게 칸 높이의 3% 만큼 내린다
        var drop = (h * 3) / 100;
        // 아래 간격은 풍속과 단위 사이와 같은 비율 (글자 높이의 절반)
        var used = pad + drop + cap + max(2, cap / 2);
        if (h - used < 28) {     // 풍속 숫자 자리가 먼저다
            return 0;
        }

        // 영문·각도는 한글보다 한 단계 작게 쓴다. 줄 높이(used)는 그대로 두어
        // 아래 풍속·단위 크기가 설정에 따라 달라지지 않게 한다
        var di = (ko || hi == 0) ? hi : hi - 1;
        dc.setColor(color, Graphics.COLOR_TRANSPARENT);
        dc.drawText(tx + tw / 2, y + pad + drop + (cap - Layout.DIR_CAP[di]) / 2, dirFont(di), head, Graphics.TEXT_JUSTIFY_CENTER);
        return used;
    }
    hidden function relColor(rel) {
        if (rel < 60 || rel >= 300) {
            return mDark ? Graphics.COLOR_RED : Graphics.COLOR_DK_RED;     // 맞바람
        }
        if (rel >= 150 && rel < 210) {
            return mDark ? Graphics.COLOR_BLUE : Graphics.COLOR_DK_BLUE;   // 뒷바람
        }
        return mDark ? Graphics.COLOR_LT_GRAY : Graphics.COLOR_DK_GRAY;    // 옆바람
    }

    // wind.svg 모양 화살표. deg: 위=0, 시계방향.
    hidden function drawNavArrow(dc, cx, cy, s, deg, color) {
        var rad = deg * Math.PI / 180.0;
        var c = Math.cos(rad);
        var sn = Math.sin(rad);
        var pts = new [4];
        for (var i = 0; i < 4; i++) {
            var px = NAV_X[i] * s;
            var py = NAV_Y[i] * s;
            pts[i] = [cx + px * c - py * sn, cy + px * sn + py * c];
        }
        dc.setColor(color, Graphics.COLOR_TRANSPARENT);
        dc.fillPolygon(pts);
    }

    // ---- 시간별 예보 -------------------------------------------------------
    //  [날씨 아이콘]  [시각 / ↗ 강수확률%]   2초마다 다음 시간으로 넘어감 (최대 12시간)

    hidden function drawForecast(dc, x, y, w, h) {
        var cfg = Config.read();
        var pad = padOf(w, h);
        var n = WeatherData.forecastCount();
        var f = null;
        if (n > 0) {
            f = WeatherData.forecast((mTick / 2) % min(n, 12));
        }

        var icon = "Z";
        var hourStr = "--";
        var sub = null;
        var toward = null;
        if (f != null) {
            var sec = WeatherData.secOfDay(f[0]);
            var s = sun();
            var night;
            if (s != null) {
                night = (sec < s[0] || sec > s[1]);
            } else {
                night = (sec < 6 * 3600 || sec > 18 * 3600);
            }
            icon = WeatherData.iconChar(f[1], night);
            hourStr = fmtHour(sec / 3600, cfg.use24h);
            if (f[2] != null) {
                sub = f[2].format("%d") + "%";
            }
            toward = f[3];
        }

        var wi = Layout.fitWx(((w - 2 * pad) * 0.5).toNumber(), h - 2 * pad);
        var wf = wxFont(wi);
        // 아이콘 칸은 가장 넓은 아이콘 폭으로 고정 -> 날씨가 바뀌어도 오른쪽 글자 크기 그대로
        var boxW = Layout.WX_ADV[wi];
        dc.setColor(mAccent, Graphics.COLOR_TRANSPARENT);
        dc.drawText(x + pad + boxW / 2, y + (h - Layout.WX_CAP[wi]) / 2, wf, icon, Graphics.TEXT_JUSTIFY_CENTER);

        var tx = x + pad + boxW + max(3, pad);
        var tw = x + w - pad - tx;
        if (tw < 14) {
            return;
        }
        // 글자 수와 상관없이 같은 크기: 시각은 "23"/"11p", 아래 줄은 화살표 + "100%" 자리 확보
        drawValueStack(dc, tx, y, tw, h, pad, hourStr, cfg.use24h ? "00" : "00p", cfg.use24h ? 2 : 3, sub, 6.4, toward);
    }

    // ---- 일출 / 일몰 --------------------------------------------------------
    //  위아래 2줄(또는 칸이 납작하면 좌우 2칸). 이미 지난 시각은 흐리게.

    hidden function drawSun(dc, x, y, w, h) {
        var cfg = Config.read();
        var pad = padOf(w, h);
        var s = sun();
        var riseStr = "--:--";
        var setStr = "--:--";
        var riseDim = false;
        var setDim = false;
        if (s != null) {
            riseStr = fmtTime(s[0], cfg.use24h);
            setStr = fmtTime(s[1], cfg.use24h);
            var now = WeatherData.secOfDay(Time.now());
            riseDim = now > s[0];
            setDim = now > s[1];
        }
        var len = cfg.use24h ? 5 : 6;     // "17:20" / "12:59p" 기준으로 고정 (날마다 크기 안 바뀌게)
        var innerW = w - 2 * pad;
        var innerH = h - 2 * pad;

        // A) 위아래
        var rowH = innerH / 2;
        var aWi = Layout.fitWx((innerW * 0.38).toNumber(), rowH);
        var ref = cfg.use24h ? "00:00" : "00:00p";
        var aTi = capMain(dc, ref, innerW - Layout.WX_ADV[aWi] - pad, (rowH * 0.8).toNumber(), len);
        // B) 좌우
        var colW = (innerW - pad) / 2;
        var bWi = Layout.fitWx((colW * 0.42).toNumber(), innerH);
        var bTi = capMain(dc, ref, colW - Layout.WX_ADV[bWi] - 2, (innerH * 0.6).toNumber(), len);

        if (Layout.TW_CAP[aTi] >= Layout.TW_CAP[bTi]) {
            drawSunRow(dc, x + pad, y + pad, innerW, rowH, aWi, aTi, "G", riseStr, riseDim);
            drawSunRow(dc, x + pad, y + pad + rowH, innerW, innerH - rowH, aWi, aTi, "g", setStr, setDim);
        } else {
            drawSunRow(dc, x + pad, y + pad, colW, innerH, bWi, bTi, "G", riseStr, riseDim);
            drawSunRow(dc, x + pad + colW + pad, y + pad, colW, innerH, bWi, bTi, "g", setStr, setDim);
        }
    }

    hidden function drawSunRow(dc, x, y, w, h, wi, ti, icon, text, dim) {
        var wf = wxFont(wi);
        var tf = twFont(ti);
        var iw = dc.getTextWidthInPixels(icon, wf);
        var textW = dc.getTextWidthInPixels(text, tf);
        var gap = max(2, Layout.TW_CAP[ti] / 4);
        var total = iw + gap + textW;
        var x0 = x + (w - total) / 2;
        if (x0 < x) { x0 = x; }
        dc.setColor(dim ? mDim : mAccent, Graphics.COLOR_TRANSPARENT);
        dc.drawText(x0, y + (h - Layout.WX_CAP[wi]) / 2, wf, icon, Graphics.TEXT_JUSTIFY_LEFT);
        dc.setColor(dim ? mDim : mFg, Graphics.COLOR_TRANSPARENT);
        dc.drawText(x0 + iw + gap, y + (h - Layout.TW_CAP[ti]) / 2, tf, text, Graphics.TEXT_JUSTIFY_LEFT);
    }

    // ---- 달 ---------------------------------------------------------------
    //  [달 모양(실제 위상으로 그림)]  [밝기% / 월령d]

    hidden function drawMoon(dc, x, y, w, h) {
        var pad = padOf(w, h);
        var m = Astro.moon(Time.now().value());
        var el = m[0];
        var illum = m[1];
        var age = m[2];

        var d = min(h - 2 * pad, (w * 0.42).toNumber());
        var r = d / 2.0 - 1;
        var cx = x + pad + d / 2.0;
        var cy = y + h / 2.0;
        var south = (LocationStore.lat != null && LocationStore.lat < 0);
        drawMoonDisk(dc, cx, cy, r, el, south);

        var tx = x + pad + d + max(3, pad);
        var tw = x + w - pad - tx;
        if (tw < 14) {
            return;
        }
        var pct = (illum + 0.5).toNumber();
        if (pct > 100) { pct = 100; }
        drawValueStack(dc, tx, y, tw, h, pad, pct.format("%d") + "%", "100%", 4, age.format("%.1f") + "d", 6, null);
    }

    // el: 이각(0=삭, 180=망). 북반구는 차오를 때 오른쪽이 밝다.
    hidden function drawMoonDisk(dc, cx, cy, r, el, south) {
        dc.setColor(mDark ? Graphics.COLOR_DK_GRAY : Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
        dc.fillCircle(cx, cy, r);

        var k = Math.cos(el * Math.PI / 180.0);
        if (k > 0.995) {
            return;                       // 삭 - 밝은 부분 없음
        }
        var side = (el < 180) ? 1 : -1;
        if (south) { side = -side; }

        var steps = 12;
        var pts = new [steps * 2 + 2];
        var n = 0;
        for (var i = 0; i <= steps; i++) {
            var t = -Math.PI / 2 + Math.PI * i / steps;
            pts[n] = [cx + side * r * Math.cos(t), cy + r * Math.sin(t)];
            n++;
        }
        for (var j = steps; j >= 0; j--) {
            var t2 = -Math.PI / 2 + Math.PI * j / steps;
            pts[n] = [cx + side * k * r * Math.cos(t2), cy + r * Math.sin(t2)];
            n++;
        }
        dc.setColor(mAccent, Graphics.COLOR_TRANSPARENT);
        dc.fillPolygon(pts);
    }

    // ---- 공통: 오른쪽 텍스트 영역 (큰 값 + 아래 작은 줄) -----------------------
    //  mainSlots/subSlots: 글자 수 대신 쓰는 "확보할 칸 수". 값이 바뀌어도
    //  ("1p" -> "11p", "4.6" -> "12", "56%" -> "100%") 폰트 크기가 흔들리지 않게 한다.
    //  subSlots > 0 이면 아래 줄 자리를 항상 확보 (값이 null 이어도 위 숫자 크기 유지).
    //  arrowDeg != null 이면 아래 줄 앞에 작은 방향 화살표.

    hidden function drawValueStack(dc, tx, y, tw, h, pad, main, ref, mainSlots, sub, subSlots, arrowDeg) {
        var avail = h - 2 * pad;
        var hasSub = (subSlots > 0);
        var mi = capMain(dc, ref, tw, (avail * (hasSub ? 0.6 : 0.85)).toNumber(), mainSlots + 0.2);
        var si = 0;
        var subW = 0;
        var arrowS = 0;
        var gapV = 0;
        if (hasSub) {
            si = Layout.fitTw(tw, (avail * 0.3).toNumber(), subSlots);
            while (si > 0 && Layout.TW_CAP[si] > Layout.TW_CAP[mi] * 0.7) { si--; }
            gapV = max(2, Layout.TW_CAP[si] / 2);
        }
        var totalH = Layout.TW_CAP[mi] + (hasSub ? gapV + Layout.TW_CAP[si] : 0);
        var top = y + (h - totalH) / 2;
        var cxT = tx + tw / 2;

        dc.setColor(mFg, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cxT, top, twFont(mi), main, Graphics.TEXT_JUSTIFY_CENTER);

        if (hasSub && (sub != null || arrowDeg != null)) {
            var sy = top + Layout.TW_CAP[mi] + gapV;
            var sf = twFont(si);
            if (sub != null) {
                subW = dc.getTextWidthInPixels(sub, sf);
            }
            if (arrowDeg != null) {
                arrowS = Layout.TW_CAP[si] / 2.0;
            }
            var arrowGap = (arrowDeg != null && sub != null) ? max(2, (arrowS / 2).toNumber()) : 0;
            var total = (arrowS * 2) + arrowGap + subW;
            var x0 = cxT - total / 2;
            if (arrowDeg != null) {
                drawNavArrow(dc, x0 + arrowS, sy + arrowS, arrowS, arrowDeg, mDim);
            }
            if (sub != null) {
                dc.setColor(mDim, Graphics.COLOR_TRANSPARENT);
                dc.drawText(x0 + arrowS * 2 + arrowGap, sy, sf, sub, Graphics.TEXT_JUSTIFY_LEFT);
            }
        }
    }

    // 숫자는 다른 zz+ 앱 "두번째 항목" 크기로 통일 (ref = 가장 넓은 값의 실제 폭으로 판단).
    // 칸이 좁아 안 들어가면 예전처럼 들어가는 가장 큰 크기.
    hidden function capMain(dc, ref, maxW, maxH, nChars) {
        var s = Layout.subTw();
        var refW = dc.getTextWidthInPixels(ref, twFont(s));
        if (Layout.TW_CAP[s] <= maxH && refW <= maxW) {
            return s;
        }
        // 실제 폭 기준 칸 수 (예: "100%" 는 4칸이 아니라 약 3.4칸) -> 사다리에서 고름
        var slots = refW.toFloat() / Layout.TW_ADV[s];
        if (slots > nChars) { slots = nChars; }
        return Layout.fitTw(maxW, maxH, slots);
    }

    // ---- 폰트 ---------------------------------------------------------------

    hidden function twFont(i) {
        if (i < 0) { i = 0; }
        if (i >= Layout.TW_ALL) { i = Layout.TW_ALL - 1; }
        if (mTwCache[i] == null) {
            // 스택을 아끼려고 twRez 를 거치지 않고 여기서 바로 고른다
            var rz;
            switch (i) {
                case 0:  rz = Rez.Fonts.Tw16;  break;
                case 1:  rz = Rez.Fonts.Tw20;  break;
                case 2:  rz = Rez.Fonts.Tw24;  break;
                case 3:  rz = Rez.Fonts.Tw30;  break;
                case 4:  rz = Rez.Fonts.Tw38;  break;
                case 5:  rz = Rez.Fonts.Tw48;  break;
                case 6:  rz = Rez.Fonts.Tw60;  break;
                case 7:  rz = Rez.Fonts.Tw76;  break;
                case 8:  rz = Rez.Fonts.Tw96;  break;
                case 10: rz = Rez.Fonts.TwS20; break;
                case 11: rz = Rez.Fonts.TwS24; break;
                case 12: rz = Rez.Fonts.TwS36; break;
                case 13: rz = Rez.Fonts.TwS41; break;
                default: rz = Rez.Fonts.Tw120;
            }
            mTwCache[i] = WatchUi.loadResource(rz);
        }
        return mTwCache[i];
    }

    hidden function dirFont(i) {
        if (i < 0) { i = 0; }
        if (i >= Layout.DIR_N) { i = Layout.DIR_N - 1; }
        if (mDirCache[i] == null) {
            mDirCache[i] = WatchUi.loadResource(dirRez(i));
        }
        return mDirCache[i];
    }

    hidden function wxFont(i) {
        if (i < 0) { i = 0; }
        if (i >= Layout.WX_N) { i = Layout.WX_N - 1; }
        if (mWxCache[i] == null) {
            mWxCache[i] = WatchUi.loadResource(wxRez(i));
        }
        return mWxCache[i];
    }

    hidden function dirRez(i) {
        switch (i) {
            case 0:  return Rez.Fonts.Dir12;
            case 1:  return Rez.Fonts.Dir19;
            case 2:  return Rez.Fonts.Dir24;
            case 3:  return Rez.Fonts.Dir32;
            default: return Rez.Fonts.Dir41;
        }
    }

    hidden function wxRez(i) {
        switch (i) {
            case 0:  return Rez.Fonts.Wx20;
            case 1:  return Rez.Fonts.Wx26;
            case 2:  return Rez.Fonts.Wx32;
            case 3:  return Rez.Fonts.Wx40;
            case 4:  return Rez.Fonts.Wx52;
            case 5:  return Rez.Fonts.Wx64;
            case 6:  return Rez.Fonts.Wx80;
            default: return Rez.Fonts.Wx100;
        }
    }

    // ---- helpers ------------------------------------------------------------

    hidden function fmtTime(sec, use24h) {
        sec = sec.toNumber() % 86400;
        if (sec < 0) { sec += 86400; }
        var hh = sec / 3600;
        var mm = (sec % 3600) / 60;
        if (use24h) {
            return hh.format("%d") + ":" + mm.format("%02d");
        }
        var suffix = (hh >= 12) ? "p" : "a";
        var h12 = hh % 12;
        if (h12 == 0) { h12 = 12; }
        return h12.format("%d") + ":" + mm.format("%02d") + suffix;
    }

    hidden function fmtHour(hh, use24h) {
        if (use24h) {
            return hh.format("%02d");
        }
        var suffix = (hh >= 12) ? "p" : "a";
        var h12 = hh % 12;
        if (h12 == 0) { h12 = 12; }
        return h12.format("%d") + suffix;
    }

    hidden function padOf(w, h) {
        var p = (min(w, h) * 0.06).toNumber();
        return (p < 2) ? 2 : p;
    }

    hidden function norm360(a) {
        while (a < 0) { a += 360; }
        while (a >= 360) { a -= 360; }
        return a;
    }

    hidden function min(a, b) { return (a < b) ? a : b; }
    hidden function max(a, b) { return (a > b) ? a : b; }
}
