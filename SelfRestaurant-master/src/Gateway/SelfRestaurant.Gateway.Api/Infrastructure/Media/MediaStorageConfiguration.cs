namespace SelfRestaurant.Gateway.Api.Infrastructure.Media;

public static class MediaStorageConfiguration
{
    public static void Configure(IServiceCollection services, IConfiguration configuration)
    {
        var provider = configuration["MediaStorage:Provider"] ?? "Local";
        if (provider.Equals("Local", StringComparison.OrdinalIgnoreCase))
            services.AddSingleton<IDishMediaStorage, LocalDishMediaStorage>();
        else if (provider.Equals("Supabase", StringComparison.OrdinalIgnoreCase))
        {
            // Validate before serving traffic; values never appear in configuration errors.
            var settings = SupabaseMediaSettings.FromConfiguration(configuration);
            services.AddSingleton(settings);
            services.AddHttpClient<IDishMediaStorage, SupabaseDishMediaStorage>(http =>
                http.Timeout = TimeSpan.FromSeconds(30))
                .ConfigurePrimaryHttpMessageHandler(() => new HttpClientHandler { AllowAutoRedirect = false });
        }
        else if (provider.Equals("S3", StringComparison.OrdinalIgnoreCase))
        {
            var settings = S3MediaSettings.FromConfiguration(configuration);
            services.AddSingleton(settings);
            services.AddSingleton<Amazon.S3.IAmazonS3>(_ => new Amazon.S3.AmazonS3Client(
                Amazon.RegionEndpoint.GetBySystemName(settings.Region)));
            services.AddSingleton<IS3ObjectWriter, AwsS3ObjectWriter>();
            services.AddSingleton<IDishMediaStorage, S3DishMediaStorage>();
        }
        else throw new InvalidOperationException("Unsupported MediaStorage provider.");
    }
}
