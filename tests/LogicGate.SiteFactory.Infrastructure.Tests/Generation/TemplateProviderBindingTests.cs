using LogicGate.SiteFactory.Application.Modules;
using LogicGate.SiteFactory.Domain;
using LogicGate.SiteFactory.Infrastructure.Generation.V2;
using LogicGate.SiteFactory.ModuleSdk;
using Xunit;

namespace LogicGate.SiteFactory.Infrastructure.Tests.Generation;

public sealed class TemplateProviderBindingTests
{
    private static readonly ModuleId Owner = new("sample-module");
    private static readonly ModuleVersion Version = new("3.0.0+Build");
    private static readonly TemplateIdentity Requested = new("Guide", "2.0.0");
    private static readonly ProductId Product = new("Docs");
    private static CancellationToken Token => TestContext.Current.CancellationToken;

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task ExactIdentityRetainsTheRegisteredDescriptorAndIndependentProvider(bool exactFirst)
    {
        ModuleCatalog modules = Catalog();
        TemplateDefinition exact = Definition(["Docs", "docs"]);
        TemplateDefinition older = Definition(["Docs"], version: "1.0.0");
        TemplateDefinition otherCase = Definition(["Docs"], id: "guide");
        CountingProvider provider = new(TemplateCatalogResult.Success(exactFirst
            ? [exact, older, otherCase]
            : [otherCase, older, exact]));

        var result = await TemplateProviderBinding.ResolveAsync(modules, Owner, Version, provider, Requested, Product, Token);

        Assert.Null(result.Error);
        Assert.NotNull(result.Binding);
        Assert.Same(Assert.Single(modules.Modules), result.Binding.Module);
        Assert.Same(provider, result.Binding.Provider);
        Assert.Same(exact, result.Binding.Template);
        Assert.Equal(Product, result.Binding.Product);
        Assert.Equal(Token, provider.ReceivedToken);
        provider.AssertReads(1);
    }

    [Fact]
    public async Task InvalidCatalogStopsBeforeProviderAccess()
    {
        ModuleRegistration registration = Registration();
        await AssertModuleFailureAsync(new ModuleCatalog([registration, registration]), Owner, Version,
            TemplateBindingFailure.InvalidModuleCatalog);
    }

    [Fact]
    public async Task UnknownModuleStopsBeforeProviderAccess() =>
        await AssertModuleFailureAsync(Catalog(), new("another-module"), Version, TemplateBindingFailure.ModuleNotFound);

    [Theory]
    [InlineData("3.0.1")]
    [InlineData("3.0.0+build")]
    public async Task ModuleVersionIncludesOrdinalBuildMetadata(string version) =>
        await AssertModuleFailureAsync(Catalog(), Owner, new(version), TemplateBindingFailure.ModuleVersionMismatch);

    [Fact]
    public async Task FailedCatalogIsNotAnEmptySuccess() =>
        await AssertCatalogFailureAsync(TemplateCatalogResult.Failure(TemplateReadFailure.ContentUnavailable),
            TemplateBindingFailure.CatalogReadFailed);

    [Fact]
    public async Task EmptyCatalogHasNoMatch() =>
        await AssertCatalogFailureAsync(TemplateCatalogResult.Success([]), TemplateBindingFailure.TemplateNotFound);

    [Theory]
    [InlineData("guide", "2.0.0")]
    [InlineData("Guide", "1.0.0")]
    public async Task NeitherCaseNorVersionCanFallBack(string id, string version) =>
        await AssertCatalogFailureAsync(TemplateCatalogResult.Success([Definition(["Docs"], id, version)]),
            TemplateBindingFailure.TemplateNotFound);

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task ProductCannotDisambiguateDuplicateIdentities(bool supportedFirst)
    {
        TemplateDefinition supported = Definition(["Docs"]);
        TemplateDefinition unsupported = Definition(["other"]);
        await AssertCatalogFailureAsync(TemplateCatalogResult.Success(supportedFirst
            ? [supported, unsupported]
            : [unsupported, supported]), TemplateBindingFailure.DuplicateTemplate);
    }

    [Fact]
    public async Task ProductMatchingIsOrdinal() =>
        await AssertCatalogFailureAsync(TemplateCatalogResult.Success([Definition(["docs"])]),
            TemplateBindingFailure.UnsupportedProduct);

    [Theory]
    [InlineData("Docs")]
    [InlineData("other")]
    public async Task DuplicateProductsInvalidateTheSelectedDeclaration(string duplicate) =>
        await AssertCatalogFailureAsync(TemplateCatalogResult.Success([Definition(["Docs", duplicate, duplicate])]),
            TemplateBindingFailure.DuplicateProduct);

    [Fact]
    public async Task PreCancellationPreventsCatalogAccess()
    {
        using CancellationTokenSource source = new();
        source.Cancel();
        CountingProvider provider = new(TemplateCatalogResult.Success([]));
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() =>
            TemplateProviderBinding.ResolveAsync(Catalog(), Owner, Version, provider, Requested, Product, source.Token));
        provider.AssertReads(0);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task CancellationDuringReadPropagatesEvenIfProviderReturnsSuccess(bool observeCancellation)
    {
        using CancellationTokenSource source = new();
        TaskCompletionSource gate = new(TaskCreationOptions.RunContinuationsAsynchronously);
        CountingProvider provider = new(TemplateCatalogResult.Success([Definition(["Docs"])]), gate.Task, observeCancellation);
        Task pending = TemplateProviderBinding.ResolveAsync(Catalog(), Owner, Version, provider, Requested, Product, source.Token);
        Assert.False(pending.IsCompleted);
        Assert.Equal(source.Token, provider.ReceivedToken);
        source.Cancel();
        gate.SetResult();
        OperationCanceledException error = await Assert.ThrowsAnyAsync<OperationCanceledException>(() => pending);
        Assert.Equal(source.Token, error.CancellationToken);
        provider.AssertReads(1);
    }

    private static async Task AssertModuleFailureAsync(ModuleCatalog modules, ModuleId id, ModuleVersion version,
        TemplateBindingFailure expected)
    {
        CountingProvider provider = new(TemplateCatalogResult.Success([Definition(["Docs"])]));
        var result = await TemplateProviderBinding.ResolveAsync(modules, id, version, provider, Requested, Product, Token);
        Assert.Null(result.Binding);
        Assert.Equal(expected, result.Error);
        provider.AssertReads(0);
    }

    private static async Task AssertCatalogFailureAsync(TemplateCatalogResult catalog, TemplateBindingFailure expected)
    {
        CountingProvider provider = new(catalog);
        var result = await TemplateProviderBinding.ResolveAsync(Catalog(), Owner, Version, provider, Requested, Product, Token);
        Assert.Null(result.Binding);
        Assert.Equal(expected, result.Error);
        provider.AssertReads(1);
    }

    private static ModuleCatalog Catalog() => new([Registration()]);
    private static ModuleRegistration Registration() => new(Owner.Value, Version.Value, new SampleModule());

    private static TemplateDefinition Definition(string[] products, string id = "Guide", string version = "2.0.0") =>
        new(new(id, version), products, [new("home", "index.html", "page", TemplateFilePolicy.Generated)]);

    private sealed class SampleModule : ISiteFactoryModule
    {
        public ModuleDescriptor Descriptor { get; } = new(Owner, Version, []);
    }

    private sealed class CountingProvider(TemplateCatalogResult catalog, Task? gate = null, bool observeCancellation = true)
        : ISiteFactoryTemplateProvider
    {
        private int catalogReads;
        private int contentReads;
        internal CancellationToken ReceivedToken { get; private set; }

        public async Task<TemplateCatalogResult> ReadCatalogAsync(CancellationToken cancellationToken = default)
        {
            catalogReads++;
            ReceivedToken = cancellationToken;
            if (gate is not null) await gate;
            if (observeCancellation) cancellationToken.ThrowIfCancellationRequested();
            return catalog;
        }

        public Task<TemplateContentResult> ReadContentAsync(TemplateIdentity templateIdentity, string contentKey,
            TemplateRenderContext context, CancellationToken cancellationToken = default)
        {
            contentReads++;
            throw new InvalidOperationException("Binding must not read content.");
        }

        internal void AssertReads(int expected)
        {
            Assert.Equal(expected, catalogReads);
            Assert.Equal(0, contentReads);
        }
    }
}
