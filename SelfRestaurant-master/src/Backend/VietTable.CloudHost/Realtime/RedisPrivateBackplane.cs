using System.Text.Json;
using Microsoft.AspNetCore.SignalR;
using StackExchange.Redis;
using VietTable.CloudHost.Diagnostics;

namespace VietTable.CloudHost.Realtime;

// AWS deployment: Redis (ElastiCache) pub/sub carries SignalR group events between the
// EC2 instances behind the load balancer. Same envelope and validation as the Supabase
// transport; payloads are never logged. Redis lives in a private subnet, reachable only
// from the instances' security group.
public sealed class RedisPrivateBackplane<THub> : IPrivateBackplane<THub>, IDisposable where THub : Hub
{
    private const int MaxMessageBytes = 1024 * 1024;
    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web);
    private readonly SemaphoreSlim gate = new(1);
    private readonly ILogger<RedisPrivateBackplane<THub>> logger;
    private readonly RealtimeDiagnostics diagnostics;
    private readonly ConfigurationOptions? options;
    private readonly RedisChannel channel;
    private ConnectionMultiplexer? connection;
    private ChannelMessageQueue? queue;
    public bool Enabled { get; }

    public RedisPrivateBackplane(IConfiguration configuration, RealtimeDiagnostics diagnostics,
        ILogger<RedisPrivateBackplane<THub>> logger)
    {
        this.diagnostics = diagnostics; this.logger = logger;
        Enabled = string.Equals(configuration["Realtime:Provider"], "Redis", StringComparison.Ordinal);
        channel = RedisChannel.Literal("viettable-" + diagnostics.Reference("backplane:" +
            configuration["CloudHost:EnvironmentNamespace"] + ":" + typeof(THub).FullName));
        if (!Enabled) return;
        var text = configuration["Realtime:Redis:Configuration"];
        if (string.IsNullOrWhiteSpace(text))
            throw new InvalidOperationException("Realtime:Redis:Configuration is required for the Redis backplane.");
        try { options = ConfigurationOptions.Parse(text); }
        catch { throw new InvalidOperationException("Invalid Redis realtime configuration (value redacted)."); }
        // Never block startup or crash on a transient Redis outage: publish falls back to local delivery.
        options.AbortOnConnectFail = false;
    }

    public RedisChannel Channel => channel;

    public async Task AttachAsync(Func<PrivateGroupEvent, Task> deliver)
    {
        if (!Enabled) return;
        await gate.WaitAsync();
        try
        {
            if (queue is not null) return;
            var subscriber = (await ConnectAsync()).GetSubscriber();
            queue = await subscriber.SubscribeAsync(channel);
            queue.OnMessage(async message => await ReceiveAsync(message.Message, deliver));
            Trace("bridge-subscribed", "none");
        }
        finally { gate.Release(); }
    }

    // One subscription per process for its whole lifetime: cheaper than resubscribing
    // whenever the last local client leaves, and reconnects are handled by the client library.
    public Task DetachAsync() => Task.CompletedTask;

    public async Task PublishAsync(PrivateGroupEvent message, CancellationToken ct)
    {
        if (!Enabled) return;
        if (!message.IsValid()) throw new InvalidOperationException("Unsupported private realtime event.");
        ct.ThrowIfCancellationRequested();
        var body = JsonSerializer.Serialize(message, Json);
        await (await ConnectAsync()).GetSubscriber().PublishAsync(channel, body);
        // Broker acceptance is NOT an acknowledgement from the customer's UI.
    }

    public async Task ReceiveAsync(RedisValue value, Func<PrivateGroupEvent, Task> deliver)
    {
        try
        {
            if (value.IsNullOrEmpty) return;
            byte[] bytes = value!;
            if (bytes.Length > MaxMessageBytes) { Trace("bridge-rejected", "too-large"); return; }
            var envelope = JsonSerializer.Deserialize<PrivateGroupEvent>(bytes, Json);
            if (envelope is null || !envelope.IsValid()) { Trace("bridge-rejected", "invalid"); return; }
            await deliver(envelope);
        }
        catch (Exception error) { Trace("bridge-receive-failed", error.GetType().Name); }
    }

    private async Task<ConnectionMultiplexer> ConnectAsync()
    {
        if (connection is not null) return connection;
        var created = await ConnectionMultiplexer.ConnectAsync(options!);
        var existing = Interlocked.CompareExchange(ref connection, created, null);
        if (existing is null) return created;
        created.Dispose(); // a concurrent caller won the race
        return existing;
    }

    private void Trace(string stage, string errorType) => logger.LogInformation(
        "RealtimeTrace stage={Stage} instance={Instance} transport=redis errorType={ErrorType} utc={Utc}",
        stage, diagnostics.InstanceId, errorType, DateTimeOffset.UtcNow);

    public void Dispose() { queue?.Unsubscribe(); connection?.Dispose(); gate.Dispose(); }
}
