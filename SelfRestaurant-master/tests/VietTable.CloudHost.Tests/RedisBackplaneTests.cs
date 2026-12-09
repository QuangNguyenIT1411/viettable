using System.Text;
using System.Text.Json;
using Microsoft.AspNetCore.SignalR;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.Logging.Abstractions;
using StackExchange.Redis;
using VietTable.CloudHost.Diagnostics;
using VietTable.CloudHost.Realtime;
using Xunit;

public sealed class RedisBackplaneTests
{
    private sealed class TestHub : Hub;

    private static IConfiguration Config(string? provider, string? redis = "localhost:6379", string ns = "aws-test") =>
        new ConfigurationBuilder().AddInMemoryCollection(new Dictionary<string, string?> {
            ["Realtime:Provider"] = provider, ["Realtime:Redis:Configuration"] = redis,
            ["CloudHost:EnvironmentNamespace"] = ns, ["MobileJwt:SigningKey"] = "test-signing-key-for-realtime-diagnostics" }).Build();

    private static RedisPrivateBackplane<TestHub> Create(IConfiguration config) =>
        new(config, new RealtimeDiagnostics(config), NullLogger<RedisPrivateBackplane<TestHub>>.Instance);

    private static PrivateGroupEvent Event(string method = "orderUpdated") =>
        new(Guid.NewGuid().ToString("N"), "ABCDEF0123456789ABCDEF01", method,
            [JsonSerializer.SerializeToElement(new { orderId = 7 }, new JsonSerializerOptions(JsonSerializerDefaults.Web))]);

    [Theory]
    [InlineData("Redis", typeof(RedisPrivateBackplane<>))]
    [InlineData("SupabasePrivate", typeof(SupabasePrivateBackplane<>))]
    [InlineData("redis", typeof(SupabasePrivateBackplane<>))]
    [InlineData(null, typeof(SupabasePrivateBackplane<>))]
    public void Provider_selects_implementation(string? provider, Type expected) =>
        Assert.Equal(expected, PrivateBackplane.ImplementationFor(Config(provider)));

    [Fact]
    public async Task Disabled_backplane_never_connects()
    {
        using var backplane = Create(Config("SupabasePrivate", redis: null));
        Assert.False(backplane.Enabled);
        await backplane.AttachAsync(_ => throw new InvalidOperationException("must not deliver"));
        await backplane.PublishAsync(Event(), CancellationToken.None); // no Redis configured: must be a no-op
    }

    [Theory]
    [InlineData(null)]
    [InlineData("")]
    [InlineData("   ")]
    public void Enabled_without_configuration_fails_closed(string? redis) =>
        Assert.Throws<InvalidOperationException>(() => Create(Config("Redis", redis)));

    [Fact]
    public void Instances_of_one_environment_share_a_channel_that_hides_the_namespace()
    {
        using var first = Create(Config("Redis"));
        using var second = Create(Config("Redis"));
        using var other = Create(Config("Redis", ns: "other-env"));
        Assert.Equal(first.Channel, second.Channel);
        Assert.NotEqual(first.Channel, other.Channel);
        Assert.DoesNotContain("aws-test", first.Channel.ToString());
    }

    [Fact]
    public async Task Valid_envelope_is_delivered()
    {
        using var backplane = Create(Config("Redis"));
        var sent = Event("paymentUpdated");
        PrivateGroupEvent? received = null;
        await backplane.ReceiveAsync(JsonSerializer.Serialize(sent, new JsonSerializerOptions(JsonSerializerDefaults.Web)),
            e => { received = e; return Task.CompletedTask; });
        Assert.NotNull(received);
        Assert.Equal(sent.EventId, received!.EventId);
        Assert.Equal(7, received.Arguments[0].GetProperty("orderId").GetInt32());
    }

    [Fact]
    public async Task Malformed_unknown_or_oversized_messages_are_dropped_without_throwing()
    {
        using var backplane = Create(Config("Redis"));
        var delivered = 0;
        Task Count(PrivateGroupEvent _) { delivered++; return Task.CompletedTask; }
        await backplane.ReceiveAsync("not json", Count);
        await backplane.ReceiveAsync(RedisValue.Null, Count);
        await backplane.ReceiveAsync(JsonSerializer.Serialize(Event("client-chosen-method")), Count);
        await backplane.ReceiveAsync(Encoding.UTF8.GetBytes(new string('x', 1024 * 1024 + 1)), Count);
        Assert.Equal(0, delivered);
    }

    [Fact]
    public async Task Delivery_failure_does_not_escape_the_subscriber_loop()
    {
        using var backplane = Create(Config("Redis"));
        await backplane.ReceiveAsync(JsonSerializer.Serialize(Event(), new JsonSerializerOptions(JsonSerializerDefaults.Web)),
            _ => throw new InvalidOperationException("local send failed"));
    }
}
