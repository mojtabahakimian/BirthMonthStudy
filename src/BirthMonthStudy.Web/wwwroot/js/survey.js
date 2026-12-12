/*
 * BirthMonthStudy — participant questionnaire.
 *
 * Scientific safeguards implemented here:
 *  - The 38 statements and the 3 open questions come from the server in an order
 *    randomized per participant (the order is stored with the participant).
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
  var PER_PAGE = 6;

  var MONTHS = ["فروردین", "اردیبهشت", "خرداد", "تیر", "مرداد", "شهریور", "مهر", "آبان", "آذر", "دی", "بهمن", "اسفند"];
  var CERTAINTY = [[1, "صددرصد مطمئنم واقعی است (تولد در بیمارستان یا تایید قطعی خانواده)"], [2, "کمی شک دارم، یا تاریخ شناسنامه‌ام با تاریخ واقعی فرق دارد"]];
  var LEVELS = [[1, "زیاد"], [2, "متوسط"], [3, "کم یا اصلاً"]];
  var AGES = [[1, "زیر ۲۰"], [2, "۲۰ تا ۲۹"], [3, "۳۰ تا ۳۹"], [4, "۴۰ تا ۴۹"], [5, "۵۰ به بالا"]];
  var GENDERS = [[1, "زن"], [2, "مرد"], [3, "ترجیح می‌دهم نگویم"]];

  var app = document.getElementById("app");
  var config = null;
  var state = null;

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

    app.appendChild(el("div", { cls: "card" }, [
      el("h2", { text: "به پژوهش ما خوش آمدید" }),
      el("p", { text: "این پژوهش دربارهٔ الگوهای رفتاری آدم‌ها در کار، پول و روابط روزمره است. پر کردن پرسش‌نامه حدود ۱۰ دقیقه طول می‌کشد." }),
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

  function totalPages() { return Math.ceil(state.statements.length / PER_PAGE) + 2; } // statements + open + profile

  function showPage() {
    var statementPages = Math.ceil(state.statements.length / PER_PAGE);
    setProgress(state.page / totalPages());
    if (state.page < statementPages) return showStatements(state.page);
    if (state.page === statementPages) return showOpen();
    return showProfile();
  }

  function go(delta) { state.page += delta; save(); showPage(); }

  function showStatements(pageIndex) {
    clear();
    var items = state.statements.slice(pageIndex * PER_PAGE, (pageIndex + 1) * PER_PAGE);
    var card = el("div", { cls: "card" }, [
      el("h2", { text: "بخش اول: جمله‌ها (" + fa(pageIndex + 1) + " از " + fa(Math.ceil(state.statements.length / PER_PAGE)) + ")" }),
      el("p", { cls: "muted", text: "به هر جمله بر اساس رفتار واقعی خودتان در کار و زندگی از ۰ تا ۱۰ امتیاز دهید. ۰ یعنی «تقریباً هرگز» و ۱۰ یعنی «بسیار شدید و همیشگی»." })
    ]);
    var blocks = {};
    items.forEach(function (q) {
      var buttons = [];
      var scale = el("div", { cls: "scale", role: "radiogroup", "aria-label": q.text });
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
          });
          buttons.push(b);
          scale.appendChild(b);
        })(v);
      }
      var block = el("div", { cls: "item" }, [
        el("div", { cls: "item-text", text: q.text }),
        scale,
        el("div", { cls: "scale-labels" }, [el("span", { text: "۰ تقریباً هرگز" }), el("span", { text: "۱۰ بسیار شدید و همیشگی" })]),
        el("div", { cls: "scale-legend", text: "۰ = تقریباً هرگز  ···  ۱۰ = بسیار شدید و همیشگی" })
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
      el("p", { cls: "muted", text: "در چند جمله و به زبان خودتان بنویسید. لطفاً مشخصات فردی خود را در پاسخ‌ها نیاورید." })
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
    card.appendChild(el("p", { cls: "notice", text: "پیش از ادامه، پاسخ‌هایتان را مرور کنید. پس از ورود به بخش مشخصات پایه، دیگر نمی‌توانید پاسخ‌های قبلی را ویرایش کنید." }));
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
      el("p", { cls: "notice", text: "پاسخ‌های این صفحه پیش از ارسال روی همین دستگاه رمزگذاری می‌شوند و فقط ناظر بی‌طرف پژوهش می‌تواند آن‌ها را باز کند." })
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

    card.appendChild(el("label", { cls: "field", text: "چقدر از واقعی بودن این تاریخ تولد مطمئن هستید؟" }));
    card.appendChild(radioGroup("c", CERTAINTY, p.c || null, function (v) { p.c = v; save(); }));
    card.appendChild(el("label", { cls: "field", text: "ویژگی‌هایی را که معمولاً به متولدین ماه شما نسبت می‌دهند چقدر می‌شناسید؟" }));
    card.appendChild(radioGroup("k", LEVELS, p.k || null, function (v) { p.k = v; save(); }));
    card.appendChild(el("label", { cls: "field", text: "چقدر باور دارید ماه تولد روی شخصیت آدم اثر دارد؟" }));
    card.appendChild(radioGroup("b", LEVELS, p.b || null, function (v) { p.b = v; save(); }));
    card.appendChild(el("label", { cls: "field", for: "age", text: "بازهٔ سنی (اختیاری)" }));
    card.appendChild(select("age", AGES, p.a || null, "ترجیح می‌دهم نگویم", function (v) { p.a = v; save(); }));
    card.appendChild(el("label", { cls: "field", for: "gender", text: "جنسیت (اختیاری)" }));
    card.appendChild(select("gender", GENDERS, p.g || null, "انتخاب نشده", function (v) { p.g = v; save(); }));

    var err = el("p", { cls: "error" });
    var submit = el("button", { cls: "btn", type: "button", text: "ثبت نهایی" });
    submit.addEventListener("click", async function () {
      err.textContent = "";
      if (!p.m || !p.d || !p.c || !p.k || !p.b) {
        err.textContent = "لطفاً ماه و روز تولد و سه سؤال بعدی را پاسخ دهید.";
        return;
      }
      submit.setAttribute("disabled", "disabled");
      submit.textContent = "در حال ثبت…";
      try {
        await doSubmit();
        markDone();
        showThanks();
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
    var profile = {
      v: 1,
      t: state.token || "",
      m: p.m, d: p.d, c: p.c, k: p.k, b: p.b,
      a: p.a || 0, g: p.g || 0,
      h: await sha256Hex(canonicalAnswers(answers, opens))
    };
    var encrypted = await encryptProfile(profile);

    await api("api/submit", {
      sessionId: state.sessionId,
      answers: answers,
      openAnswers: opens,
      encryptedProfile: encrypted,
      clientDurationSec: Math.round((Date.now() - state.startedAt) / 1000)
    });
  }

  function showThanks() {
    clear();
    setProgress(1);
    app.appendChild(el("div", { cls: "card" }, [
      el("h2", { text: "از شرکت شما صمیمانه سپاسگزاریم" }),
      el("p", { text: "پاسخ‌های شما ثبت شد. اگر لینک این پرسش‌نامه را دارید، لطفاً تا پایان پژوهش دربارهٔ سؤال‌های آن با دیگر شرکت‌کننده‌ها صحبت نکنید تا نتیجه دقیق بماند." })
    ]));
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
