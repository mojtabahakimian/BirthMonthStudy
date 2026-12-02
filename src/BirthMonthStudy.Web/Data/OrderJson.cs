using System.Text.Json;
using BirthMonthStudy.Web.Models;

namespace BirthMonthStudy.Web.Data;

public static class OrderJson
{
    private static readonly JsonSerializerOptions Options = new() { PropertyNamingPolicy = JsonNamingPolicy.CamelCase };

    public static string Serialize(QuestionOrder order) =>
        JsonSerializer.Serialize(new { s = order.S, o = order.O });

    public static QuestionOrder Deserialize(string json)
    {
        var raw = JsonSerializer.Deserialize<RawOrder>(json, Options)
                  ?? throw new InvalidOperationException("Invalid question order JSON.");
        return new QuestionOrder(raw.S ?? new List<string>(), raw.O ?? new List<string>());
    }

    private sealed class RawOrder
    {
        public List<string>? S { get; set; }
        public List<string>? O { get; set; }
    }
}
