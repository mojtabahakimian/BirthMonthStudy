using System.Threading.RateLimiting;
using BirthMonthStudy.Web;
using BirthMonthStudy.Web.Data;
using BirthMonthStudy.Web.Endpoints;
using BirthMonthStudy.Web.Services;
using Microsoft.Extensions.Options;

var builder = WebApplication.CreateBuilder(args);

builder.Services.Configure<StudyOptions>(builder.Configuration.GetSection(StudyOptions.SectionName));

// Storage: SQL Server for the real study, in-memory only for trying the app.
var storage = builder.Configuration[$"{StudyOptions.SectionName}:Storage"] ?? "Sql";
if (string.Equals(storage, "Memory", StringComparison.OrdinalIgnoreCase))
{
    var file = Path.GetFileName(builder.Configuration[$"{StudyOptions.SectionName}:QuestionsFile"] ?? "questions.json");
    var path = Path.Combine(builder.Environment.ContentRootPath, "Data", file);
    builder.Services.AddSingleton<IStudyStore>(new MemoryStudyStore(path));
}
else
{
    var cs = builder.Configuration.GetConnectionString("Default");
    if (string.IsNullOrWhiteSpace(cs))
        throw new InvalidOperationException("ConnectionStrings:Default is not set in appsettings.json.");
    builder.Services.AddSingleton<IStudyStore>(new SqlStudyStore(cs));
}

builder.Services.AddSingleton(sp => new PublicKeyInfo(sp.GetRequiredService<IOptions<StudyOptions>>().Value.PublicKeyPem));

builder.Services.AddRateLimiter(o =>
{
    o.RejectionStatusCode = StatusCodes.Status429TooManyRequests;
    static string Key(HttpContext h) => h.Connection.RemoteIpAddress?.ToString() ?? "unknown";
    o.AddPolicy("start", h => RateLimitPartition.GetFixedWindowLimiter(Key(h),
        _ => new FixedWindowRateLimiterOptions { PermitLimit = 20, Window = TimeSpan.FromMinutes(10) }));
    o.AddPolicy("submit", h => RateLimitPartition.GetFixedWindowLimiter(Key(h),
        _ => new FixedWindowRateLimiterOptions { PermitLimit = 20, Window = TimeSpan.FromMinutes(10) }));
    o.AddPolicy("admin", h => RateLimitPartition.GetFixedWindowLimiter(Key(h),
        _ => new FixedWindowRateLimiterOptions { PermitLimit = 60, Window = TimeSpan.FromMinutes(1) }));
});

var app = builder.Build();

// Startup checks, written to the log so a wrong setting is noticed before the study starts.
{
    var o = app.Services.GetRequiredService<IOptions<StudyOptions>>().Value;
    var key = app.Services.GetRequiredService<PublicKeyInfo>();
    var log = app.Logger;
    if (!key.IsValid) log.LogWarning("Study is CLOSED: {Error}", key.Error);
    else log.LogInformation("Public key fingerprint: {Fingerprint}", key.Fingerprint);
    if (!o.RequireInviteToken) log.LogWarning("RequireInviteToken is false: anyone with the link can submit, and fabricated rows cannot be ruled out.");
    if (string.IsNullOrWhiteSpace(o.IpHashSalt)) log.LogWarning("Study:IpHashSalt is empty; set a long random value.");
    if (string.Equals(storage, "Memory", StringComparison.OrdinalIgnoreCase)) log.LogWarning("Storage=Memory: demo mode, data is lost on restart.");
    log.LogInformation("Questionnaire variant: {Variant}", o.IsOneQuestion ? "OneQuestion" : "Main");
    try
    {
        // A variant pointed at the other study's questions would run the wrong questionnaire.
        var qs = app.Services.GetRequiredService<IStudyStore>().GetActiveQuestionsAsync(CancellationToken.None).GetAwaiter().GetResult();
        int b = qs.Count(q => q.Section == 'B'), c = qs.Count(q => q.Section == 'C');
        var expected = o.IsOneQuestion ? (2, 0) : (50, 3);
        if ((b, c) != expected)
            log.LogWarning("Variant {Variant} expects {EB} statements and {EC} open questions, but the store has {B} and {C}. Check the database / QuestionsFile.",
                o.IsOneQuestion ? "OneQuestion" : "Main", expected.Item1, expected.Item2, b, c);
    }
    catch (Exception ex)
    {
        log.LogWarning("Could not read the questions at startup: {Error}", ex.Message);
    }
}

if (!app.Environment.IsDevelopment())
{
    app.UseHsts();
}
app.UseHttpsRedirection();

app.Use(async (ctx, next) =>
{
    var h = ctx.Response.Headers;
    h["Content-Security-Policy"] = "default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'";
    h["X-Content-Type-Options"] = "nosniff";
    h["X-Frame-Options"] = "DENY";
    h["Referrer-Policy"] = "no-referrer";   // the invite token is in the URL; never leak it
    h["Cache-Control"] = ctx.Request.Path.StartsWithSegments("/api") ? "no-store" : "no-cache";
    await next();
});

app.UseDefaultFiles();
app.UseStaticFiles();
app.UseRateLimiter();

app.MapParticipantEndpoints();
app.MapAdminEndpoints();

app.Run();

public partial class Program { }
