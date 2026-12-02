namespace BirthMonthStudy.Web;

public sealed class StudyOptions
{
    public const string SectionName = "Study";

    /// <summary>Master switch. When false, nobody can start the questionnaire.</summary>
    public bool IsOpen { get; set; } = true;

    /// <summary>Optional closing time (UTC). After it the study is closed automatically.</summary>
    public DateTime? CloseAtUtc { get; set; }

    /// <summary>
    /// When true, a participant needs a one-time invite link (?t=TOKEN) created by the third party.
    /// Strongly recommended: without it anyone with the public key could add fabricated rows.
    /// </summary>
    public bool RequireInviteToken { get; set; } = true;

    /// <summary>The third party's RSA public key (PEM, "-----BEGIN PUBLIC KEY-----"). Created with tools/keygen.html.</summary>
    public string PublicKeyPem { get; set; } = "";

    /// <summary>Password for the admin page (/admin/). Leave empty to disable the admin API.</summary>
    public string AdminKey { get; set; } = "";

    /// <summary>Random secret used to hash IP addresses (so raw IPs are never stored).</summary>
    public string IpHashSalt { get; set; } = "";

    /// <summary>"Sql" (SQL Server, default) or "Memory" (demo/testing only, data is lost on restart).</summary>
    public string Storage { get; set; } = "Sql";

    public bool IsAcceptingNow(DateTime utcNow) =>
        IsOpen && (CloseAtUtc is null || utcNow < CloseAtUtc.Value) && !string.IsNullOrWhiteSpace(PublicKeyPem);
}
