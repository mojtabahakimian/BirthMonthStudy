using System.Data;
using System.Text;
using BirthMonthStudy.Web.Models;
using Microsoft.Data.SqlClient;

namespace BirthMonthStudy.Web.Data;

/// <summary>SQL Server storage. All SQL is parameterized.</summary>
public sealed class SqlStudyStore : IStudyStore
{
    private readonly string _connectionString;

    public SqlStudyStore(string connectionString) => _connectionString = connectionString;

    private async Task<SqlConnection> OpenAsync(CancellationToken ct)
    {
        var cn = new SqlConnection(_connectionString);
        await cn.OpenAsync(ct);
        return cn;
    }

    private static SqlCommand Cmd(SqlConnection cn, string sql, SqlTransaction? tx = null) =>
        new(sql, cn, tx) { CommandType = CommandType.Text, CommandTimeout = 30 };

    private static void Add(SqlCommand cmd, string name, SqlDbType type, object? value, int size = 0)
    {
        var p = size > 0 ? new SqlParameter(name, type, size) : new SqlParameter(name, type);
        p.Value = value ?? DBNull.Value;
        cmd.Parameters.Add(p);
    }

    public async Task<IReadOnlyList<QuestionRecord>> GetActiveQuestionsAsync(CancellationToken ct)
    {
        await using var cn = await OpenAsync(ct);
        await using var cmd = Cmd(cn, @"SELECT QuestionCode, Section, SortOrder, QuestionText, ExpectedValue
                                         FROM dbo.Questions WHERE IsActive = 1 ORDER BY SortOrder;");
        var list = new List<QuestionRecord>();
        await using var rd = await cmd.ExecuteReaderAsync(ct);
        while (await rd.ReadAsync(ct))
        {
            list.Add(new QuestionRecord(
                rd.GetString(0).Trim(),
                rd.GetString(1)[0],
                rd.GetInt16(2),
                rd.GetString(3),
                rd.IsDBNull(4) ? null : rd.GetByte(4)));
        }
        return list;
    }

    public async Task<StartOutcome> StartAsync(string? tokenHash, Func<QuestionOrder> newOrder, string? ipHash, string? userAgent, CancellationToken ct)
    {
        await using var cn = await OpenAsync(ct);
        await using var tx = (SqlTransaction)await cn.BeginTransactionAsync(IsolationLevel.ReadCommitted, ct);

        if (tokenHash is not null)
        {
            // Lock the token row so two parallel starts with the same link cannot both create sessions.
            await using (var check = Cmd(cn, @"SELECT UsedAtUtc FROM dbo.InviteTokens WITH (UPDLOCK, HOLDLOCK)
                                               WHERE TokenHash = @h;", tx))
            {
                Add(check, "@h", SqlDbType.Char, tokenHash, 64);
                var result = await check.ExecuteScalarAsync(ct);
                if (result is null)
                {
                    await tx.RollbackAsync(ct);
                    return new StartOutcome(StartStatus.InvalidToken, Guid.Empty, null);
                }
                if (result is not DBNull)
                {
                    await tx.RollbackAsync(ct);
                    return new StartOutcome(StartStatus.TokenAlreadyUsed, Guid.Empty, null);
                }
            }

            await using (var existing = Cmd(cn, @"SELECT TOP (1) SessionId, QuestionOrder FROM dbo.Participants
                                                  WHERE TokenHash = @h AND Status = 'Started'
                                                  ORDER BY ParticipantId DESC;", tx))
            {
                Add(existing, "@h", SqlDbType.Char, tokenHash, 64);
                await using var rd = await existing.ExecuteReaderAsync(ct);
                if (await rd.ReadAsync(ct))
                {
                    var sid = rd.GetGuid(0);
                    var order = OrderJson.Deserialize(rd.GetString(1));
                    await rd.CloseAsync();
                    await tx.CommitAsync(ct);
                    return new StartOutcome(StartStatus.Resumed, sid, order);
                }
            }
        }

        var sessionId = Guid.NewGuid();
        var newQuestionOrder = newOrder();
        await using (var insert = Cmd(cn, @"INSERT INTO dbo.Participants (SessionId, TokenHash, Status, QuestionOrder, IpHash, UserAgent)
                                            VALUES (@sid, @h, 'Started', @order, @ip, @ua);", tx))
        {
            Add(insert, "@sid", SqlDbType.UniqueIdentifier, sessionId);
            Add(insert, "@h", SqlDbType.Char, tokenHash, 64);
            Add(insert, "@order", SqlDbType.NVarChar, OrderJson.Serialize(newQuestionOrder), -1);
            Add(insert, "@ip", SqlDbType.Char, ipHash, 64);
            Add(insert, "@ua", SqlDbType.NVarChar, Truncate(userAgent, 300), 300);
            await insert.ExecuteNonQueryAsync(ct);
        }
        await tx.CommitAsync(ct);
        return new StartOutcome(StartStatus.Created, sessionId, newQuestionOrder);
    }

    public async Task<SessionInfo?> GetSessionAsync(Guid sessionId, CancellationToken ct)
    {
        await using var cn = await OpenAsync(ct);
        await using var cmd = Cmd(cn, @"SELECT ParticipantId, Status, QuestionOrder, TokenHash
                                         FROM dbo.Participants WHERE SessionId = @sid;");
        Add(cmd, "@sid", SqlDbType.UniqueIdentifier, sessionId);
        await using var rd = await cmd.ExecuteReaderAsync(ct);
        if (!await rd.ReadAsync(ct)) return null;
        return new SessionInfo(
            rd.GetInt32(0),
            sessionId,
            rd.GetString(1),
            OrderJson.Deserialize(rd.GetString(2)),
            rd.IsDBNull(3) ? null : rd.GetString(3));
    }

    public async Task<CompleteOutcome> CompleteAsync(SessionInfo session, CompletionData data, CancellationToken ct)
    {
        await using var cn = await OpenAsync(ct);
        await using var tx = (SqlTransaction)await cn.BeginTransactionAsync(IsolationLevel.ReadCommitted, ct);

        // 1. Guard: only a 'Started' session can be completed (protects against double submit).
        await using (var guard = Cmd(cn, @"UPDATE dbo.Participants
                                           SET Status = 'Completed', SubmittedAtUtc = SYSUTCDATETIME(),
                                               ClientDurationSec = @dur, EncryptedProfile = @enc
                                           WHERE ParticipantId = @pid AND Status = 'Started';", tx))
        {
            Add(guard, "@dur", SqlDbType.Int, data.ClientDurationSec);
            Add(guard, "@enc", SqlDbType.VarChar, data.EncryptedProfile, 1024);
            Add(guard, "@pid", SqlDbType.Int, session.ParticipantId);
            if (await guard.ExecuteNonQueryAsync(ct) == 0)
            {
                await tx.RollbackAsync(ct);
                return new CompleteOutcome(CompleteStatus.AlreadyCompleted, null);
            }
        }

        // 2. Consume the invite token.
        if (session.TokenHash is not null)
        {
            await using var tok = Cmd(cn, @"UPDATE dbo.InviteTokens SET UsedAtUtc = SYSUTCDATETIME()
                                            WHERE TokenHash = @h AND UsedAtUtc IS NULL;", tx);
            Add(tok, "@h", SqlDbType.Char, session.TokenHash, 64);
            if (await tok.ExecuteNonQueryAsync(ct) == 0)
            {
                await tx.RollbackAsync(ct);
                return new CompleteOutcome(CompleteStatus.TokenAlreadyUsed, null);
            }
        }

        // 3. Answers (one multi-row INSERT).
        var sb = new StringBuilder("INSERT INTO dbo.Answers (ParticipantId, QuestionCode, Value, DisplayPosition) VALUES ");
        await using (var ins = Cmd(cn, "", tx))
        {
            Add(ins, "@pid", SqlDbType.Int, session.ParticipantId);
            for (var i = 0; i < data.Answers.Count; i++)
            {
                var a = data.Answers[i];
                if (i > 0) sb.Append(',');
                sb.Append($"(@pid, @c{i}, @v{i}, @p{i})");
                Add(ins, $"@c{i}", SqlDbType.VarChar, a.Code, 4);
                Add(ins, $"@v{i}", SqlDbType.TinyInt, (byte)a.Value);
                Add(ins, $"@p{i}", SqlDbType.SmallInt, (short)a.Position);
            }
            sb.Append(';');
            ins.CommandText = sb.ToString();
            await ins.ExecuteNonQueryAsync(ct);
        }

        // 4. Open answers.
        foreach (var o in data.OpenAnswers)
        {
            await using var ins = Cmd(cn, @"INSERT INTO dbo.OpenAnswers (ParticipantId, QuestionCode, AnswerText, DisplayPosition)
                                            VALUES (@pid, @c, @t, @p);", tx);
            Add(ins, "@pid", SqlDbType.Int, session.ParticipantId);
            Add(ins, "@c", SqlDbType.VarChar, o.Code, 4);
            Add(ins, "@t", SqlDbType.NVarChar, o.Text, 2000);
            Add(ins, "@p", SqlDbType.SmallInt, (short)o.Position);
            await ins.ExecuteNonQueryAsync(ct);
        }

        // 5. Gap-free public code (P01, P02, ...), assigned only now.
        string code;
        await using (var seq = Cmd(cn, @"DECLARE @n INT = NEXT VALUE FOR dbo.ParticipantCodeSeq;
                                         DECLARE @code VARCHAR(10) =
                                             CASE WHEN @n < 100 THEN 'P' + RIGHT('0' + CAST(@n AS VARCHAR(10)), 2)
                                                  ELSE 'P' + CAST(@n AS VARCHAR(10)) END;
                                         UPDATE dbo.Participants SET PublicCode = @code WHERE ParticipantId = @pid;
                                         SELECT @code;", tx))
        {
            Add(seq, "@pid", SqlDbType.Int, session.ParticipantId);
            code = (string)(await seq.ExecuteScalarAsync(ct))!;
        }

        await tx.CommitAsync(ct);
        return new CompleteOutcome(CompleteStatus.Completed, code);
    }

    public async Task<int> AddTokenHashesAsync(IReadOnlyCollection<string> hashes, CancellationToken ct)
    {
        await using var cn = await OpenAsync(ct);
        var added = 0;
        foreach (var h in hashes)
        {
            await using var cmd = Cmd(cn, @"IF NOT EXISTS (SELECT 1 FROM dbo.InviteTokens WHERE TokenHash = @h)
                                             INSERT INTO dbo.InviteTokens (TokenHash) VALUES (@h);");
            Add(cmd, "@h", SqlDbType.Char, h, 64);
            added += Math.Max(0, await cmd.ExecuteNonQueryAsync(ct));
        }
        return added;
    }

    public async Task<StudyStats> GetStatsAsync(CancellationToken ct)
    {
        await using var cn = await OpenAsync(ct);
        await using var cmd = Cmd(cn, @"SELECT
            (SELECT COUNT(*) FROM dbo.Participants WHERE Status = 'Started'),
            (SELECT COUNT(*) FROM dbo.Participants WHERE Status = 'Completed'),
            (SELECT COUNT(*) FROM dbo.InviteTokens),
            (SELECT COUNT(*) FROM dbo.InviteTokens WHERE UsedAtUtc IS NOT NULL);");
        await using var rd = await cmd.ExecuteReaderAsync(ct);
        await rd.ReadAsync(ct);
        return new StudyStats(rd.GetInt32(0), rd.GetInt32(1), rd.GetInt32(2), rd.GetInt32(3));
    }

    public async Task<IReadOnlyList<CompletedRow>> GetCompletedAsync(CancellationToken ct)
    {
        await using var cn = await OpenAsync(ct);

        // Freeze membership across the three reads. New submissions belong to the next export.
        await using (var snapshot = Cmd(cn, @"SELECT ParticipantId INTO #Completed
                                              FROM dbo.Participants WHERE Status = 'Completed';"))
            await snapshot.ExecuteNonQueryAsync(ct);

        var answers = new Dictionary<int, Dictionary<string, int>>();
        await using (var cmd = Cmd(cn, @"SELECT a.ParticipantId, a.QuestionCode, a.Value FROM dbo.Answers a
                                         JOIN #Completed p ON p.ParticipantId = a.ParticipantId;"))
        await using (var rd = await cmd.ExecuteReaderAsync(ct))
        {
            while (await rd.ReadAsync(ct))
            {
                var pid = rd.GetInt32(0);
                if (!answers.TryGetValue(pid, out var d)) answers[pid] = d = new Dictionary<string, int>();
                d[rd.GetString(1).Trim()] = rd.GetByte(2);
            }
        }

        var opens = new Dictionary<int, Dictionary<string, string>>();
        await using (var cmd = Cmd(cn, @"SELECT o.ParticipantId, o.QuestionCode, o.AnswerText FROM dbo.OpenAnswers o
                                         JOIN #Completed p ON p.ParticipantId = o.ParticipantId;"))
        await using (var rd = await cmd.ExecuteReaderAsync(ct))
        {
            while (await rd.ReadAsync(ct))
            {
                var pid = rd.GetInt32(0);
                if (!opens.TryGetValue(pid, out var d)) opens[pid] = d = new Dictionary<string, string>();
                d[rd.GetString(1).Trim()] = rd.GetString(2);
            }
        }

        var rows = new List<CompletedRow>();
        await using (var cmd = Cmd(cn, @"SELECT ParticipantId, PublicCode, StartedAtUtc, SubmittedAtUtc, ClientDurationSec,
                                                TokenHash, IpHash, QuestionOrder, EncryptedProfile
                                         FROM dbo.Participants WHERE ParticipantId IN (SELECT ParticipantId FROM #Completed)
                                         ORDER BY ParticipantId;"))
        await using (var rd = await cmd.ExecuteReaderAsync(ct))
        {
            while (await rd.ReadAsync(ct))
            {
                var pid = rd.GetInt32(0);
                rows.Add(new CompletedRow(
                    rd.IsDBNull(1) ? "" : rd.GetString(1),
                    rd.GetDateTime(2),
                    rd.IsDBNull(3) ? rd.GetDateTime(2) : rd.GetDateTime(3),
                    rd.IsDBNull(4) ? null : rd.GetInt32(4),
                    rd.IsDBNull(5) ? null : rd.GetString(5),
                    rd.IsDBNull(6) ? null : rd.GetString(6),
                    answers.TryGetValue(pid, out var a) ? a : new Dictionary<string, int>(),
                    opens.TryGetValue(pid, out var o) ? o : new Dictionary<string, string>(),
                    rd.GetString(7),
                    rd.IsDBNull(8) ? "" : rd.GetString(8)));
            }
        }
        return rows;
    }

    public async Task LogAsync(string action, string? detail, string? ipHash, CancellationToken ct)
    {
        await using var cn = await OpenAsync(ct);
        await using var cmd = Cmd(cn, "INSERT INTO dbo.AuditLog (Action, Detail, IpHash) VALUES (@a, @d, @ip);");
        Add(cmd, "@a", SqlDbType.VarChar, action, 50);
        Add(cmd, "@d", SqlDbType.NVarChar, Truncate(detail, 500), 500);
        Add(cmd, "@ip", SqlDbType.Char, ipHash, 64);
        await cmd.ExecuteNonQueryAsync(ct);
    }

    private static string? Truncate(string? s, int max) => s is null ? null : (s.Length <= max ? s : s[..max]);
}
