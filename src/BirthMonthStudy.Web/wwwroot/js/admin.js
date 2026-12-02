(function () {
  "use strict";
  var KEY = "bms_admin_key";
  var $ = function (id) { return document.getElementById(id); };

  function getKey() { return $("adminKey").value || sessionStorage.getItem(KEY) || ""; }

  async function call(path, options) {
    options = options || {};
    options.headers = Object.assign({ "X-Admin-Key": getKey() }, options.headers || {});
    options.cache = "no-store";
    var res = await fetch(path, options);
    if (!res.ok) {
      var msg = "خطا (" + res.status + ")";
      try { var j = await res.json(); if (j && j.message) msg = j.message; } catch (e) { }
      throw new Error(msg);
    }
    return res;
  }

  async function refresh() {
    var s = await (await call("../api/admin/stats")).json();
    $("sCompleted").textContent = s.completed;
    $("sInProgress").textContent = s.inProgress;
    $("sTokens").textContent = s.tokensIssued;
    $("sTokensUsed").textContent = s.tokensUsed;
    $("sFingerprint").textContent = s.keyFingerprint || "(کلید تنظیم نشده)";
    var meta = [
      s.isOpen ? "پژوهش باز است" : "پژوهش بسته است",
      s.requireInviteToken ? "فقط با لینک دعوت" : "هشدار: بدون لینک دعوت (هر کسی می‌تواند پاسخ دهد)",
      "ذخیره‌سازی: " + s.storage
    ];
    if (s.closeAtUtc) meta.push("بسته شدن خودکار (UTC): " + s.closeAtUtc);
    if (s.keyError) meta.push("خطای کلید: " + s.keyError);
    $("sMeta").textContent = meta.join(" · ");
  }

  async function login() {
    $("loginError").textContent = "";
    try {
      await refresh();
      sessionStorage.setItem(KEY, getKey());
      ["statsCard", "tokensCard", "exportCard"].forEach(function (id) { $(id).hidden = false; });
    } catch (e) {
      $("loginError").textContent = e.message;
    }
  }

  async function download(path) {
    $("exportError").textContent = "";
    try {
      var res = await call(path);
      var blob = await res.blob();
      var name = "export.csv";
      var cd = res.headers.get("Content-Disposition") || "";
      var m = /filename\*?=(?:UTF-8'')?"?([^";]+)"?/i.exec(cd);
      if (m) name = decodeURIComponent(m[1]);
      var a = document.createElement("a");
      a.href = URL.createObjectURL(blob);
      a.download = name;
      document.body.appendChild(a);
      a.click();
      setTimeout(function () { URL.revokeObjectURL(a.href); a.remove(); }, 1000);
    } catch (e) {
      $("exportError").textContent = e.message;
    }
  }

  $("hashFile").addEventListener("change", async function () {
    var f = $("hashFile").files[0];
    if (f) $("hashText").value = await f.text();
  });

  $("uploadBtn").addEventListener("click", async function () {
    $("uploadResult").textContent = "";
    var hashes = $("hashText").value.split(/[\s,;]+/).map(function (x) { return x.trim(); }).filter(function (x) { return /^[0-9a-fA-F]{64}$/.test(x); });
    if (!hashes.length) { $("uploadResult").textContent = "هیچ هش معتبری پیدا نشد."; return; }
    try {
      var r = await (await call("../api/admin/tokens", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ hashes: hashes }) })).json();
      $("uploadResult").textContent = r.received + " هش دریافت شد، " + r.added + " مورد جدید ثبت شد.";
      await refresh();
    } catch (e) {
      $("uploadResult").textContent = e.message;
    }
  });

  $("loginBtn").addEventListener("click", login);
  $("refreshBtn").addEventListener("click", function () { refresh().catch(function (e) { $("loginError").textContent = e.message; }); });
  $("fullBtn").addEventListener("click", function () { download("../api/admin/export/full.csv"); });
  $("respBtn").addEventListener("click", function () { download("../api/admin/export/responses.csv"); });

  if (sessionStorage.getItem(KEY)) login();
})();
