using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using BirthMonthStudy.Web.Models;

namespace BirthMonthStudy.Web.Services;

public static class Hashing
{
    public static string Sha256Hex(string value) =>
        Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(value))).ToLowerInvariant();

    public static string Sha256Hex(byte[] value) =>
        Convert.ToHexString(SHA256.HashData(value)).ToLowerInvariant();

    public static bool IsSha256Hex(string? s) =>
        s is { Length: 64 } && s.All(c => c is >= '0' and <= '9' or >= 'a' and <= 'f');

    /// <summary>Constant-time comparison of two secrets.</summary>
    public static bool SecretEquals(string a, string b) =>
        CryptographicOperations.FixedTimeEquals(SHA256.HashData(Encoding.UTF8.GetBytes(a)), SHA256.HashData(Encoding.UTF8.GetBytes(b)));
}

/// <summary>Cryptographically random ordering of the questions, done on the server.</summary>
public static class Randomizer
{
    public static List<string> Shuffle(IEnumerable<string> items)
    {
        var list = items.ToList();
        for (var i = list.Count - 1; i > 0; i--)
        {
            var j = RandomNumberGenerator.GetInt32(i + 1);
            (list[i], list[j]) = (list[j], list[i]);
        }
        return list;
    }
}

/// <summary>Facts about the configured public key: size of a valid ciphertext and a fingerprint the third party can check.</summary>
public sealed class PublicKeyInfo
{
    public bool IsValid { get; }
    public int CiphertextBytes { get; }
    public string Fingerprint { get; } = "";
    public string Error { get; } = "";
    public string Pem { get; } = "";

    public PublicKeyInfo(string? pem)
    {
        if (string.IsNullOrWhiteSpace(pem))
        {
            Error = "Study:PublicKeyPem is empty.";
            return;
        }
        if (pem.Contains("PRIVATE KEY", StringComparison.OrdinalIgnoreCase))
        {
            Error = "Study:PublicKeyPem must contain a public key only.";
            return;
        }
        try
        {
            using var rsa = RSA.Create();
            rsa.ImportFromPem(pem);
            if (rsa.KeySize < 2048 || rsa.KeySize > 6144)
            {
                Error = "The public key must be 2048–6144 bits to fit the encrypted profile column.";
                return;
            }
            CiphertextBytes = rsa.KeySize / 8;
            Fingerprint = FormatFingerprint(Hashing.Sha256Hex(rsa.ExportSubjectPublicKeyInfo()));
            Pem = rsa.ExportSubjectPublicKeyInfoPem();
            IsValid = true;
        }
        catch (Exception ex)
        {
            Error = "Study:PublicKeyPem could not be read: " + ex.Message;
        }
    }

    /// <summary>First 16 bytes of SHA-256(SPKI), grouped: same format as tools/keygen.html.</summary>
    public static string FormatFingerprint(string hex) =>
        string.Join(":", Enumerable.Range(0, 16).Select(i => hex.Substring(i * 2, 2))).ToUpperInvariant();
}

/// <summary>Minimal CSV writer: UTF-8 with BOM (opens correctly in Excel), every field quoted.</summary>
public static class Csv
{
    public static byte[] Build(IEnumerable<IEnumerable<string?>> rows)
    {
        var sb = new StringBuilder();
        foreach (var row in rows)
        {
            sb.Append(string.Join(",", row.Select(Quote)));
            sb.Append("\r\n");
        }
        var bom = Encoding.UTF8.GetPreamble();
        var body = Encoding.UTF8.GetBytes(sb.ToString());
        return bom.Concat(body).ToArray();
    }

    private static string Quote(string? value) => "\"" + (value ?? "").Replace("\"", "\"\"") + "\"";

    public static string Time(DateTime utc) => utc.ToString("yyyy-MM-dd HH:mm:ss", CultureInfo.InvariantCulture);
}

public static class Exports
{
    public static (List<string> statementCodes, List<string> openCodes) Columns(IReadOnlyList<QuestionRecord> questions) =>
        (questions.Where(q => q.Section == 'B').Select(q => q.Code).OrderBy(c => c, StringComparer.Ordinal).ToList(),
         questions.Where(q => q.Section == 'C').Select(q => q.Code).OrderBy(c => c, StringComparer.Ordinal).ToList());

    /// <summary>Everything the third party needs, including the encrypted profile. Never give this file to the manager.</summary>
    public static byte[] Full(IReadOnlyList<CompletedRow> rows, IReadOnlyList<QuestionRecord> questions)
    {
        var (s, o) = Columns(questions);
        var ipCounts = rows.Where(r => r.IpHash is not null).GroupBy(r => r.IpHash!).ToDictionary(g => g.Key, g => g.Count());
        var header = new List<string> { "Code", "StartedAtUtc", "SubmittedAtUtc", "ServerDurationSec", "ClientDurationSec", "SameIpCount", "TokenHash" };
        header.AddRange(s);
        header.AddRange(o);
        header.Add("QuestionOrder");
        header.Add("EncryptedProfile");

        var lines = new List<IEnumerable<string?>> { header };
        foreach (var r in rows.OrderBy(r => CodeNumber(r.PublicCode)))
        {
            var line = new List<string?>
            {
                r.PublicCode,
                Csv.Time(r.StartedAtUtc),
                Csv.Time(r.SubmittedAtUtc),
                ((int)(r.SubmittedAtUtc - r.StartedAtUtc).TotalSeconds).ToString(CultureInfo.InvariantCulture),
                r.ClientDurationSec?.ToString(CultureInfo.InvariantCulture),
                r.IpHash is null ? "" : ipCounts[r.IpHash].ToString(CultureInfo.InvariantCulture),
                r.TokenHash,
            };
            line.AddRange(s.Select(c => r.Answers.TryGetValue(c, out var v) ? v.ToString(CultureInfo.InvariantCulture) : ""));
            line.AddRange(o.Select(c => r.OpenAnswers.TryGetValue(c, out var t) ? t : ""));
            line.Add(r.OrderJson);
            line.Add(r.EncryptedProfile);
            lines.Add(line);
        }
        return Csv.Build(lines);
    }

    /// <summary>Anonymous responses in the column order of sheet 3 of the Excel workbook. No birth data.</summary>
    public static byte[] Responses(IReadOnlyList<CompletedRow> rows, IReadOnlyList<QuestionRecord> questions)
    {
        var (s, o) = Columns(questions);
        var header = new List<string> { "Code" };
        header.AddRange(s);
        header.AddRange(o);
        var lines = new List<IEnumerable<string?>> { header };
        foreach (var r in rows.OrderBy(r => CodeNumber(r.PublicCode)))
        {
            var line = new List<string?> { r.PublicCode };
            line.AddRange(s.Select(c => r.Answers.TryGetValue(c, out var v) ? v.ToString(CultureInfo.InvariantCulture) : ""));
            line.AddRange(o.Select(c => r.OpenAnswers.TryGetValue(c, out var t) ? t : ""));
            lines.Add(line);
        }
        return Csv.Build(lines);
    }

    private static int CodeNumber(string code) =>
        int.TryParse(code.TrimStart('P'), NumberStyles.Integer, CultureInfo.InvariantCulture, out var n) ? n : int.MaxValue;
}
