/*
 * BirthMonthStudy — participant questionnaire.
 *
 * Scientific safeguards implemented here:
 *  - The statements (50 in the main study, 2 in the one-question study) and the open
 *    questions come from the server in an order randomized per participant (the order
 *    is stored with the participant). /api/config says which variant this site runs.
 *  - Birth details are asked LAST, so they cannot prime the answers.
 *  - Birth details, belief, age and gender are encrypted in this browser with the
 *    third party's RSA public key. The server only ever stores ciphertext.
 *  - The ciphertext also carries the invite token and a SHA-256 of all answers,
 *    so the third party can detect any later change to the stored answers.
 *  - All text from the server is inserted with textContent (never as HTML).
 */
(function () {
  "use strict";

  var STATE_KEY = "bms_state_v1";
  var DONE_KEY = "bms_completed_v1";
  var PER_PAGE = 5;

  // Neutral behavioral axes shown locally on the thank-you screen only (never tied to birth months).
  var SUMMARY_AXES = [
    { title: "سرعت عمل و ریسک‌پذیری در برابر احتیاط", lowLabel: "احتیاط و برنامه‌ریزی", highLabel: "سرعت عمل و ریسک‌پذیری", high: ["Q01", "Q33", "Q49"], low: ["Q11", "Q42", "Q10"] },
    { title: "تنوع‌طلبی و نوآوری در برابر ثبات", lowLabel: "ثبات و روال مشخص", highLabel: "تنوع‌طلبی و نوآوری", high: ["Q03", "Q04", "Q06", "Q47"], low: ["Q18", "Q14", "Q48"] },
    { title: "جمع‌محوری در برابر استقلال شخصی", lowLabel: "استقلال و خویشتن‌داری", highLabel: "جمع‌محوری و ابرازگری", high: ["Q20", "Q38", "Q30", "Q08"], low: ["Q17", "Q22", "Q26"] },
    { title: "تحلیل و جزئی‌نگری در برابر شهود و خلاقیت", lowLabel: "شهود و خلاقیت", highLabel: "تحلیل و جزئی‌نگری", high: ["Q02", "Q25", "Q36", "Q50"], low: ["Q19", "Q34", "Q40"] }
  ];

  var MONTHS = ["فروردین", "اردیبهشت", "خرداد", "تیر", "مرداد", "شهریور", "مهر", "آبان", "آذر", "دی", "بهمن", "اسفند"];
  var CERTAINTY = [[1, "صددرصد مطمئنم واقعی است (تولد در بیمارستان یا تایید قطعی خانواده)"], [2, "کمی شک دارم، یا تاریخ شناسنامه‌ام با تاریخ واقعی فرق دارد"]];
  var LEVELS = [[1, "زیاد"], [2, "متوسط"], [3, "کم یا اصلاً"]];
  var AGES = [[1, "زیر ۲۰"], [2, "۲۰ تا ۲۹"], [3, "۳۰ تا ۳۹"], [4, "۴۰ تا ۴۹"], [5, "۵۰ به بالا"]];
  var GENDERS = [[1, "زن"], [2, "مرد"], [3, "ترجیح می‌دهم نگویم"]];
  var GENDERS_ONE = [[1, "زن"], [2, "مرد"]];
  // Solar Hijri birth years offered in the one-question study (roughly ages 13 to 95 in 1405).
  var YEAR_MIN = 1310, YEAR_MAX = 1392;

  var app = document.getElementById("app");
  var config = null;
  var state = null;

  function isOne() { return !!config && config.variant === "one"; }
  // The one-question study asks "how important is it to you…?", so its scale ends read as importance.
  function scaleLow() { return isOne() ? "اصلاً مهم نیست" : "اصلاً در مورد من صدق نمی‌کند"; }
  function scaleHigh() { return isOne() ? "خیلی مهم است" : "کاملاً در مورد من صدق می‌کند"; }

  // ---------------------------------------------------------------- helpers
  function el(tag, attrs, children) {
    var e = document.createElement(tag);
    if (attrs) {
      Object.keys(attrs).forEach(function (k) {
        if (k === "text") e.textContent = attrs[k];
        else if (k === "cls") e.className = attrs[k];
        else if (k.indexOf("on") === 0) e.addEventListener(k.substring(2), attrs[k]);
        else e.setAttribute(k, attrs[k]);
      });
    }
    (children || []).forEach(function (c) { if (c) e.appendChild(typeof c === "string" ? document.createTextNode(c) : c); });
    return e;
  }

  function fa(n) { return String(n).replace(/\d/g, function (d) { return "۰۱۲۳۴۵۶۷۸۹"[d]; }); }

  function clear() { while (app.firstChild) app.removeChild(app.firstChild); window.scrollTo(0, 0); }

  function save() { try { sessionStorage.setItem(STATE_KEY, JSON.stringify(state)); } catch (e) { /* private mode */ } }

  function load() { try { return JSON.parse(sessionStorage.getItem(STATE_KEY) || "null"); } catch (e) { return null; } }

  function markDone() { try { localStorage.setItem(DONE_KEY, "1"); sessionStorage.removeItem(STATE_KEY); } catch (e) { } }

  function isDone() { try { return localStorage.getItem(DONE_KEY) === "1"; } catch (e) { return false; } }

  function normalizeText(t) { return String(t || "").replace(/\r\n?/g, "\n").trim(); }

  function setProgress(fraction) {
    var p = document.getElementById("progress");
    if (fraction === null) { p.hidden = true; return; }
    p.hidden = false;
    document.getElementById("progressBar").style.width = Math.round(fraction * 100) + "%";
  }

  function message(title, text, isError) {
    clear();
    setProgress(null);
    app.appendChild(el("div", { cls: "card" }, [
      el("h2", { text: title }),
      el("p", { cls: isError ? "error" : "", text: text })
    ]));
  }

  async function api(path, body) {
    var res = await fetch(path, {
      method: body ? "POST" : "GET",
      headers: body ? { "Content-Type": "application/json" } : {},
      body: body ? JSON.stringify(body) : undefined,
      cache: "no-store",
      credentials: "same-origin"
    });
    var data = null;
    try { data = await res.json(); } catch (e) { }
    if (!res.ok) {
      var err = new Error((data && data.message) || "خطای ارتباط با سرور (" + res.status + ")");
      err.code = data && data.error;
      err.status = res.status;
      throw err;
    }
    return data;
  }

  // ---------------------------------------------------------------- crypto
  function pemToDer(pem) {
    var b64 = pem.replace(/-----[^-]+-----/g, "").replace(/\s+/g, "");
    var bin = atob(b64);
    var bytes = new Uint8Array(bin.length);
    for (var i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
    return bytes.buffer;
  }

  function toHex(buf) {
    return Array.prototype.map.call(new Uint8Array(buf), function (b) { return ("0" + b.toString(16)).slice(-2); }).join("");
  }

  function toBase64(buf) {
    var bytes = new Uint8Array(buf), s = "";
    for (var i = 0; i < bytes.length; i++) s += String.fromCharCode(bytes[i]);
    return btoa(s);
  }

  async function sha256Hex(text) {
    return toHex(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text)));
  }

  /** Canonical form of all answers; tools/decrypt.html rebuilds exactly this from the export. */
  function canonicalAnswers(answers, opens) {
    var sCodes = Object.keys(answers).sort();
    var oCodes = Object.keys(opens).sort();
    return JSON.stringify({
      a: sCodes.map(function (c) { return answers[c]; }),
      o: oCodes.map(function (c) { return opens[c]; })
    });
  }

  async function encryptProfile(profile) {
    var key = await crypto.subtle.importKey("spki", pemToDer(config.publicKeyPem), { name: "RSA-OAEP", hash: "SHA-256" }, false, ["encrypt"]);
    var plain = new TextEncoder().encode(JSON.stringify(profile));
    return toBase64(await crypto.subtle.encrypt({ name: "RSA-OAEP" }, key, plain));
  }

  // ---------------------------------------------------------------- screens
  function showWelcome() {
    clear();
    setProgress(null);
    var agree = el("input", { type: "checkbox", id: "agree" });
    var startBtn = el("button", { cls: "btn", text: "شروع پرسش‌نامه", disabled: "disabled" });
    var err = el("p", { cls: "error" });
    agree.addEventListener("change", function () { if (agree.checked) startBtn.removeAttribute("disabled"); else startBtn.setAttribute("disabled", "disabled"); });
    startBtn.addEventListener("click", async function () {
      startBtn.setAttribute("disabled", "disabled");
      err.textContent = "";
      try {
        var r = await api("api/start", { token: state.token || null });
        state.sessionId = r.sessionId;
        state.statements = r.statements;
        state.opens = r.openQuestions;
        state.startedAt = state.startedAt || Date.now();
        state.answers = state.answers || {};
        state.openAnswers = state.openAnswers || {};
        state.profile = state.profile || {};
        state.page = state.page || 0;
        save();
        showPage();
      } catch (e) {
        err.textContent = e.message;
        startBtn.removeAttribute("disabled");
      }
    });

    if (isOne()) {
      app.appendChild(el("div", { cls: "card" }, [
        el("h2", { text: "به پژوهش ما خوش آمدید" }),
        el("p", { text: "این پژوهش کوتاه دربارهٔ یک ویژگی رفتاری است و پر کردن آن حدود ۲ دقیقه طول می‌کشد." }),
        el("ul", { cls: "plain" }, [
          el("li", { text: "پرسش‌نامه بی‌نام است؛ نام، شماره تلفن یا ایمیل شما پرسیده نمی‌شود." }),
          el("li", { text: "در پایان تاریخ دقیق تولد و جنسیت شما پرسیده می‌شود. این بخش روی همین دستگاه رمزگذاری می‌شود و فقط ناظر بی‌طرف پژوهش می‌تواند آن را باز کند." }),
          el("li", { text: "شرکت داوطلبانه است و هر وقت بخواهید می‌توانید صفحه را ببندید. پاسخ‌ها فقط با «ثبت نهایی» ارسال می‌شوند." }),
          el("li", { text: "پاسخ درست یا غلط وجود ندارد. لطفاً بر اساس رفتار واقعی خودتان جواب دهید، نه آن‌طور که دوست دارید باشید." }),
          el("li", { text: "نتایج فقط به‌صورت جمعی بررسی می‌شود. هدف دقیق پژوهش پس از پایان آن اعلام می‌شود." })
        ]),
        el("label", { cls: "consent" }, [agree, el("span", { text: "توضیحات بالا را خواندم و با شرکت در پژوهش موافقم." })]),
        el("div", { cls: "nav" }, [startBtn]),
        err
      ]));
      return;
    }

    app.appendChild(el("div", { cls: "card" }, [
      el("h2", { text: "به پژوهش ما خوش آمدید" }),
      el("p", { cls: "announce-banner", text: "لطفاً پیش از شروع، نکات زیر را با دقت بخوانید — در پایان پرسش‌نامه، یک خلاصهٔ کوتاه و تصویری از سبک رفتاری خودتان در ۴ محور به شما نمایش داده می‌شود." }),
      el("p", { text: "این پژوهش دربارهٔ الگوهای رفتاری آدم‌ها در کار، پول و روابط روزمره است. پر کردن پرسش‌نامه حدود ۱۰ تا ۱۵ دقیقه طول می‌کشد." }),
      el("ul", { cls: "plain" }, [
        el("li", { text: "پرسش‌نامه کاملاً بی‌نام است؛ نام، شماره تلفن یا ایمیل شما پرسیده نمی‌شود." }),
        el("li", { text: "در پایان چند سؤال دربارهٔ مشخصات پایه (مثل سن و تاریخ تولد) هم هست. این بخش روی همین دستگاه رمزگذاری می‌شود و فقط ناظر بی‌طرف پژوهش می‌تواند آن را باز کند." }),
        el("li", { text: "شرکت داوطلبانه است و هر وقت بخواهید می‌توانید صفحه را ببندید. با شروع، جلسه روی سرور ثبت می‌شود. پاسخ‌ها موقتاً در این برگه می‌مانند و فقط با «ثبت نهایی» ارسال می‌شوند." }),
        el("li", { text: "پاسخ درست یا غلط وجود ندارد. لطفاً بر اساس رفتار واقعی خودتان جواب دهید، نه آن‌طور که دوست دارید باشید." }),
        el("li", { text: "نتایج فقط به‌صورت جمعی بررسی می‌شود. هدف دقیق پژوهش پس از پایان آن اعلام می‌شود." })
      ]),
      el("label", { cls: "consent" }, [agree, el("span", { text: "توضیحات بالا را خواندم و با شرکت در پژوهش موافقم." })]),
      el("div", { cls: "nav" }, [startBtn]),
      err
    ]));
  }

  function hasOpenPage() { return state.opens && state.opens.length > 0; }

  function totalPages() { return Math.ceil(state.statements.length / PER_PAGE) + (hasOpenPage() ? 1 : 0) + 1; } // statements + open + profile

  function showPage() {
    var statementPages = Math.ceil(state.statements.length / PER_PAGE);
    setProgress(state.page / totalPages());
    if (state.page < statementPages) return showStatements(state.page);
    if (state.page === statementPages && hasOpenPage()) return showOpen();
    return showProfile();
  }

  function go(delta) { state.page += delta; save(); showPage(); }

  function answeredCount() {
    return state.statements.filter(function (q) { return typeof state.answers[q.code] === "number"; }).length;
  }

  function milestoneText(pageIndex, statementPages) {
    if (statementPages >= 4 && pageIndex === Math.floor(statementPages / 2))
      return "نصف مسیر را رفتید! با همین دقت ادامه بدهید؛ در پایان خلاصهٔ سبک رفتاری خودتان را می‌بینید.";
    if (statementPages >= 3 && pageIndex === statementPages - 1)
      return "آخرین صفحهٔ جمله‌هاست! فقط چند جملهٔ دیگر مانده.";
    if (statementPages >= 6 && pageIndex === statementPages - 2)
      return "تقریباً تمام است! فقط دو صفحه از جمله‌ها باقی مانده.";
    return "";
  }

  function showStatements(pageIndex) {
    clear();
    var statementPages = Math.ceil(state.statements.length / PER_PAGE);
    var items = state.statements.slice(pageIndex * PER_PAGE, (pageIndex + 1) * PER_PAGE);
    var progressMeta = el("p", { cls: "progress-meta" });
    function updateMeta() {
      progressMeta.textContent = "پاسخ‌داده‌شده: " + fa(answeredCount()) + " از " + fa(state.statements.length) + (isOne() ? " مورد" : " جمله");
    }
    updateMeta();

    var cardChildren = [
      el("h2", { text: isOne() ? "پرسش" : "بخش اول: جمله‌ها (صفحهٔ " + fa(pageIndex + 1) + " از " + fa(statementPages) + ")" }),
      progressMeta,
      isOne() ? el("p", { cls: "announce-banner", text: "توجه: پس از رفتن به صفحهٔ بعد، دیگر نمی‌توانید پاسخ این صفحه را عوض کنید." }) : null,
      el("p", { cls: "announce-banner", text: isOne()
        ? "راهنما: به هر مورد بر اساس رفتار واقعی خودتان از ۰ تا ۱۰ عدد بدهید. ۰ یعنی «اصلاً مهم نیست» و ۱۰ یعنی «خیلی مهم است»."
        : "راهنمای امتیازدهی: به هر جمله بر اساس رفتار واقعی خودتان از ۰ تا ۱۰ امتیاز دهید. ۰ یعنی «اصلاً در مورد من صدق نمی‌کند» و ۱۰ یعنی «کاملاً در مورد من صدق می‌کند»." })
    ];
    var mText = milestoneText(pageIndex, statementPages);
    if (mText) cardChildren.push(el("p", { cls: "milestone", text: mText }));
    var card = el("div", { cls: "card" }, cardChildren);

    var blocks = {};
    items.forEach(function (q) {
      var buttons = [];
      var scale = el("div", { cls: "scale", role: "radiogroup", "aria-label": q.text });
      var check = el("span", { cls: "item-check", text: "✓" });
      for (var v = 0; v <= 10; v++) {
        (function (value) {
          var b = el("button", { type: "button", text: fa(value), "aria-pressed": "false" });
          if (state.answers[q.code] === value) { b.className = "on"; b.setAttribute("aria-pressed", "true"); }
          b.addEventListener("click", function () {
            state.answers[q.code] = value;
            save();
            buttons.forEach(function (x) { x.className = ""; x.setAttribute("aria-pressed", "false"); });
            b.className = "on";
            b.setAttribute("aria-pressed", "true");
            blocks[q.code].classList.remove("missing");
            blocks[q.code].classList.add("answered");
            updateMeta();
          });
          buttons.push(b);
          scale.appendChild(b);
        })(v);
      }
      var isAns = typeof state.answers[q.code] === "number";
      var block = el("div", { cls: isAns ? "item answered" : "item" }, [
        el("div", { cls: "item-head" }, [
          el("div", { cls: "item-text", text: q.text }),
          check
        ]),
        scale,
        el("div", { cls: "scale-labels" }, [el("span", { text: "۰ " + scaleLow() }), el("span", { text: "۱۰ " + scaleHigh() })]),
        el("div", { cls: "scale-legend", text: "۰ = " + scaleLow() + "  ···  ۱۰ = " + scaleHigh() })
      ]);
      blocks[q.code] = block;
      card.appendChild(block);
    });

    var err = el("p", { cls: "error" });
    var next = el("button", { cls: "btn", type: "button", text: "بعدی" });
    next.addEventListener("click", function () {
      var missing = items.filter(function (q) { return typeof state.answers[q.code] !== "number"; });
      if (missing.length) {
        missing.forEach(function (q) { blocks[q.code].classList.add("missing"); });
        err.textContent = "لطفاً به همهٔ جمله‌های این صفحه امتیاز دهید.";
        blocks[missing[0].code].scrollIntoView({ behavior: "smooth", block: "center" });
        return;
      }
      go(1);
    });
    var nav = el("div", { cls: "nav" }, [
      pageIndex > 0 ? el("button", { cls: "btn ghost", type: "button", text: "قبلی", onclick: function () { go(-1); } }) : el("span"),
      next
    ]);
    card.appendChild(err);
    card.appendChild(nav);
    app.appendChild(card);
  }

  function showOpen() {
    clear();
    var min = config.minOpenAnswerLength || 10, max = config.maxOpenAnswerLength || 2000;
    var card = el("div", { cls: "card" }, [
      el("h2", { text: "بخش دوم: چند سؤال کوتاه تشریحی" }),
      el("p", { cls: "announce-banner", text: "لطفاً در چند جمله و به زبان خودتان بنویسید و نام یا مشخصات فردی خود را در پاسخ‌ها نیاورید." })
    ]);
    var areas = {};
    state.opens.forEach(function (q, i) {
      var ta = el("textarea", { maxlength: String(max), id: "o_" + q.code });
      ta.value = state.openAnswers[q.code] || "";
      var counter = el("div", { cls: "counter", text: fa(ta.value.length) + " / " + fa(max) });
      ta.addEventListener("input", function () {
        state.openAnswers[q.code] = ta.value;
        counter.textContent = fa(ta.value.length) + " / " + fa(max);
        save();
      });
      areas[q.code] = ta;
      card.appendChild(el("label", { cls: "field", for: "o_" + q.code, text: fa(i + 1) + ". " + q.text }));
      card.appendChild(ta);
      card.appendChild(counter);
    });
    var err = el("p", { cls: "error" });
    var next = el("button", { cls: "btn", type: "button", text: "بعدی" });
    next.addEventListener("click", function () {
      var bad = state.opens.filter(function (q) { return normalizeText(state.openAnswers[q.code]).length < min; });
      if (bad.length) {
        err.textContent = "لطفاً به هر سؤال دست‌کم چند کلمه پاسخ دهید.";
        areas[bad[0].code].focus();
        return;
      }
      go(1);
    });
    card.appendChild(err);
    card.appendChild(el("p", { cls: "announce-banner", text: "توجه: پیش از ادامه، پاسخ‌هایتان را مرور کنید. پس از ورود به بخش مشخصات پایه، دیگر نمی‌توانید پاسخ‌های قبلی را ویرایش کنید." }));
    card.appendChild(el("div", { cls: "nav" }, [el("button", { cls: "btn ghost", type: "button", text: "قبلی", onclick: function () { go(-1); } }), next]));
    app.appendChild(card);
  }

  function radioGroup(name, options, current, onChange) {
    var wrap = el("div", { cls: "choices", role: "radiogroup" });
    var labels = [];
    options.forEach(function (opt) {
      var input = el("input", { type: "radio", name: name, value: String(opt[0]) });
      if (current === opt[0]) input.checked = true;
      var label = el("label", { cls: current === opt[0] ? "on" : "" }, [input, el("span", { text: opt[1] })]);
      input.addEventListener("change", function () {
        labels.forEach(function (l) { l.className = ""; });
        label.className = "on";
        onChange(opt[0]);
      });
      labels.push(label);
      wrap.appendChild(label);
    });
    return wrap;
  }

  function select(id, options, current, placeholder, onChange) {
    var s = el("select", { id: id });
    s.appendChild(el("option", { value: "", text: placeholder }));
    options.forEach(function (opt) {
      var o = el("option", { value: String(opt[0]), text: opt[1] });
      if (current === opt[0]) o.selected = true;
      s.appendChild(o);
    });
    s.addEventListener("change", function () { onChange(s.value === "" ? null : Number(s.value)); });
    return s;
  }

  function daysInMonth(m) { return m >= 1 && m <= 6 ? 31 : 30; }

  function showProfile() {
    clear();
    var p = state.profile;
    var card = el("div", { cls: "card" }, [
      el("h2", { text: "بخش آخر: مشخصات پایه" }),
      el("p", { cls: "announce-banner", text: "پاسخ‌های این صفحه پیش از ارسال روی همین دستگاه رمزگذاری می‌شوند و فقط ناظر بی‌طرف پژوهش می‌تواند آن‌ها را باز کند." })
    ]);

    var daySelectHolder = el("div");
    function renderDay() {
      while (daySelectHolder.firstChild) daySelectHolder.removeChild(daySelectHolder.firstChild);
      var max = p.m ? daysInMonth(p.m) : 31;
      if (p.d && p.d > max) { p.d = null; save(); }
      var opts = [];
      for (var d = 1; d <= max; d++) opts.push([d, fa(d)]);
      daySelectHolder.appendChild(select("day", opts, p.d || null, "انتخاب روز", function (v) { p.d = v; save(); }));
    }

    card.appendChild(el("label", { cls: "field", for: "month", text: "ماه تولد واقعی شما کدام است؟ (تاریخ واقعی تولد، نه لزوماً تاریخ شناسنامه)" }));
    card.appendChild(select("month", MONTHS.map(function (n, i) { return [i + 1, n]; }), p.m || null, "انتخاب ماه", function (v) { p.m = v; save(); renderDay(); }));
    card.appendChild(el("label", { cls: "field", for: "day", text: "روز تولد واقعی شما در آن ماه چندم است؟" }));
    card.appendChild(daySelectHolder);
    renderDay();
    if (isOne()) {
      var years = [];
      for (var y = YEAR_MAX; y >= YEAR_MIN; y--) years.push([y, fa(y)]);
      card.appendChild(el("label", { cls: "field", for: "year", text: "سال تولد واقعی شما (شمسی) کدام است؟" }));
      card.appendChild(select("year", years, p.y || null, "انتخاب سال", function (v) { p.y = v; save(); }));
    }

    card.appendChild(el("label", { cls: "field", text: "چقدر از واقعی بودن این تاریخ تولد مطمئن هستید؟" }));
    card.appendChild(radioGroup("c", CERTAINTY, p.c || null, function (v) { p.c = v; save(); }));
    card.appendChild(el("label", { cls: "field", text: "ویژگی‌هایی را که معمولاً به متولدین ماه شما نسبت می‌دهند چقدر می‌شناسید؟" }));
    card.appendChild(radioGroup("k", LEVELS, p.k || null, function (v) { p.k = v; save(); }));
    card.appendChild(el("label", { cls: "field", text: "چقدر باور دارید ماه تولد روی شخصیت آدم اثر دارد؟" }));
    card.appendChild(radioGroup("b", LEVELS, p.b || null, function (v) { p.b = v; save(); }));
    if (isOne()) {
      card.appendChild(el("label", { cls: "field", text: "جنسیت" }));
      card.appendChild(radioGroup("g", GENDERS_ONE, p.g || null, function (v) { p.g = v; save(); }));
    } else {
      card.appendChild(el("label", { cls: "field", for: "age", text: "بازهٔ سنی (اختیاری)" }));
      card.appendChild(select("age", AGES, p.a || null, "ترجیح می‌دهم نگویم", function (v) { p.a = v; save(); }));
      card.appendChild(el("label", { cls: "field", for: "gender", text: "جنسیت (اختیاری)" }));
      card.appendChild(select("gender", GENDERS, p.g || null, "انتخاب نشده", function (v) { p.g = v; save(); }));
    }

    var err = el("p", { cls: "error" });
    var submit = el("button", { cls: "btn", type: "button", text: "ثبت نهایی" });
    submit.addEventListener("click", async function () {
      err.textContent = "";
      if (isOne() && (!p.y || !p.m || !p.d || !p.c || !p.k || !p.b || !p.g)) {
        err.textContent = "لطفاً سال، ماه و روز تولد، جنسیت و سه سؤال دیگر این صفحه را پاسخ دهید.";
        return;
      }
      if (!p.m || !p.d || !p.c || !p.k || !p.b) {
        err.textContent = "لطفاً ماه و روز تولد و سه سؤال بعدی را پاسخ دهید.";
        return;
      }
      submit.setAttribute("disabled", "disabled");
      submit.textContent = "در حال ثبت…";
      try {
        var submittedAnswers = await doSubmit();
        markDone();
        showThanks(submittedAnswers);
      } catch (e) {
        if (e.code === "already_completed" || e.code === "token_used") {
          markDone();
          message("پرسش‌نامه قبلاً ثبت شده است", e.message, false);
          return;
        }
        err.textContent = e.message || "ثبت انجام نشد. دوباره تلاش کنید.";
        submit.removeAttribute("disabled");
        submit.textContent = "ثبت نهایی";
      }
    });
    card.appendChild(err);
    card.appendChild(el("div", { cls: "nav" }, [submit]));
    app.appendChild(card);
  }

  async function doSubmit() {
    var answers = {};
    state.statements.forEach(function (q) { answers[q.code] = state.answers[q.code]; });
    var opens = {};
    state.opens.forEach(function (q) { opens[q.code] = normalizeText(state.openAnswers[q.code]); });

    var p = state.profile;
    var h = await sha256Hex(canonicalAnswers(answers, opens));
    // v2 = one-question study: exact year, required gender, and the number of statements (n) so
    // tools/decrypt.html can tell a dropped answer column from a different questionnaire.
    var profile = isOne()
      ? { v: 2, t: state.token || "", y: p.y, m: p.m, d: p.d, c: p.c, k: p.k, b: p.b, g: p.g, n: state.statements.length, h: h }
      : { v: 1, t: state.token || "", m: p.m, d: p.d, c: p.c, k: p.k, b: p.b, a: p.a || 0, g: p.g || 0, h: h };
    var encrypted = await encryptProfile(profile);

    await api("api/submit", {
      sessionId: state.sessionId,
      answers: answers,
      openAnswers: opens,
      encryptedProfile: encrypted,
      clientDurationSec: Math.round((Date.now() - state.startedAt) / 1000)
    });
    return answers;
  }

  function buildSummaryCard(answers) {
    if (!answers) return null;
    var rows = [];
    SUMMARY_AXES.forEach(function (axis) {
      var vals = [];
      axis.high.forEach(function (c) { if (typeof answers[c] === "number") vals.push(answers[c]); });
      axis.low.forEach(function (c) { if (typeof answers[c] === "number") vals.push(10 - answers[c]); });
      if (!vals.length) return;
      var sum = vals.reduce(function (a, b) { return a + b; }, 0);
      var pct = Math.round((sum / vals.length) * 10);
      var note;
      if (pct >= 60) note = "تمایل بیشتر به «" + axis.highLabel + "» (" + fa(pct) + "٪)";
      else if (pct <= 40) note = "تمایل بیشتر به «" + axis.lowLabel + "» (" + fa(100 - pct) + "٪)";
      else note = "متعادل میان هر دو سبک (" + fa(pct) + "٪)";

      var dot = el("div", { cls: "axis-dot" });
      dot.style.left = pct + "%";
      var track = el("div", { cls: "axis-track" }, [el("div", { cls: "axis-mid" }), dot]);
      rows.push(el("div", { cls: "axis" }, [
        el("div", { cls: "axis-title", text: axis.title }),
        el("div", { cls: "axis-poles" }, [el("span", { text: axis.lowLabel }), el("span", { text: axis.highLabel })]),
        track,
        el("div", { cls: "axis-note", text: note })
      ]));
    });
    if (!rows.length) return null;
    return el("div", { cls: "card" }, [
      el("h2", { text: "خلاصهٔ سبک رفتاری شما" }),
      el("p", { cls: "muted", text: "این خلاصه فقط روی دستگاه خودتان از روی پاسخ‌های بخش اول ساخته شده است. هیچ‌کدام از دو سر هر محور بهتر یا بدتر نیست؛ صرفاً سبک‌های متفاوت رفتاری‌اند." })
    ].concat(rows));
  }

  function showThanks(submittedAnswers) {
    clear();
    setProgress(1);
    app.appendChild(el("div", { cls: "card" }, [
      el("h2", { text: "از شرکت شما صمیمانه سپاسگزاریم" }),
      el("p", { cls: "announce-banner", text: "پاسخ‌های شما با موفقیت ثبت شد. لطفاً تا پایان پژوهش دربارهٔ سؤال‌های آن با دیگر شرکت‌کننده‌ها صحبت نکنید تا نتیجه دقیق بماند." })
    ]));
    var summary = isOne() ? null : buildSummaryCard(submittedAnswers);
    if (summary) app.appendChild(summary);
  }

  // ---------------------------------------------------------------- boot
  async function boot() {
    if (!window.crypto || !crypto.subtle) {
      message("اتصال امن نیست", "این صفحه باید با https باز شود تا رمزگذاری پاسخ‌ها ممکن باشد.", true);
      return;
    }

    // Fragments stay out of HTTP request logs. Keep existing query links working.
    var params = new URLSearchParams(location.hash.startsWith("#t=") ? location.hash.slice(1) : location.search);
    var urlToken = (params.get("t") || "").trim();

    state = load() || {};
    if (urlToken && state.token && state.token !== urlToken) state = {};
    if (urlToken) state.token = urlToken;
    save();
    if (urlToken) history.replaceState(null, "", location.pathname);

    try {
      config = await api("api/config");
    } catch (e) {
      message("خطا", "ارتباط با سرور برقرار نشد. کمی بعد دوباره امتحان کنید.", true);
      return;
    }
    if (config.keyFingerprint) document.getElementById("footNote").textContent = "key " + config.keyFingerprint;
    if (isOne()) {
      var h1 = document.querySelector(".top h1");
      if (h1) h1.textContent = "پژوهش کوتاه الگوهای رفتاری";
      document.title = "پژوهش کوتاه الگوهای رفتاری";
    }

    // In open mode the browser flag is the only duplicate guard; with invite links the server enforces one use per link.
    if (!config.requireInviteToken && isDone() && !state.sessionId) {
      message("پرسش‌نامه قبلاً تکمیل شده است", "از این مرورگر قبلاً پرسش‌نامه ثبت شده است. از شرکت شما سپاسگزاریم.", false);
      return;
    }
    if (!config.isOpen) {
      message("پژوهش بسته است", "این پژوهش در حال حاضر پاسخ نمی‌پذیرد.", false);
      return;
    }
    if (config.requireInviteToken && !state.token) {
      message("لینک دعوت لازم است", "برای شرکت در این پژوهش باید از لینک شخصی‌ای که برایتان فرستاده شده وارد شوید.", false);
      return;
    }

    if (state.sessionId && state.statements) showPage();
    else showWelcome();
  }

  boot();
})();
