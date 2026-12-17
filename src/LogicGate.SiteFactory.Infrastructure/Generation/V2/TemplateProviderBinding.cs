using LogicGate.SiteFactory.Application.Modules;
using LogicGate.SiteFactory.Domain;
using LogicGate.SiteFactory.ModuleSdk;

namespace LogicGate.SiteFactory.Infrastructure.Generation.V2;

internal enum TemplateBindingFailure
{
    InvalidModuleCatalog,
    ModuleNotFound,
    ModuleVersionMismatch,
    CatalogReadFailed,
    TemplateNotFound,
    DuplicateTemplate,
    UnsupportedProduct,
    DuplicateProduct,
}

/// <summary>Host association with one catalog declaration. No artifact verification or generation authorization.</summary>
internal sealed class TemplateProviderBinding
{
    private TemplateProviderBinding(ModuleDescriptor module, ISiteFactoryTemplateProvider provider,
        TemplateDefinition template, ProductId product)
    {
        Module = module;
        Provider = provider;
        Template = template;
        Product = product;
    }

    internal ModuleDescriptor Module { get; }
    internal ISiteFactoryTemplateProvider Provider { get; }
    internal TemplateDefinition Template { get; }
    internal ProductId Product { get; }

    internal static async Task<(TemplateProviderBinding? Binding, TemplateBindingFailure? Error)> ResolveAsync(
        IModuleCatalog modules, ModuleId moduleId, ModuleVersion moduleVersion, ISiteFactoryTemplateProvider provider,
        TemplateIdentity identity, ProductId product, CancellationToken cancellationToken)
    {
        cancellationToken.ThrowIfCancellationRequested();
        ArgumentNullException.ThrowIfNull(modules);
        ArgumentNullException.ThrowIfNull(moduleId);
        ArgumentNullException.ThrowIfNull(moduleVersion);
        ArgumentNullException.ThrowIfNull(provider);
        ArgumentNullException.ThrowIfNull(identity);
        ArgumentNullException.ThrowIfNull(product);

        if (!modules.IsValid) return (null, TemplateBindingFailure.InvalidModuleCatalog);
        ModuleDescriptor? module = modules.Resolve(moduleId).Module;
        if (module is null || module.Id != moduleId) return (null, TemplateBindingFailure.ModuleNotFound);
        if (module.Version != moduleVersion) return (null, TemplateBindingFailure.ModuleVersionMismatch);

        cancellationToken.ThrowIfCancellationRequested();
        TemplateCatalogResult catalog = await provider.ReadCatalogAsync(cancellationToken).ConfigureAwait(false);
        cancellationToken.ThrowIfCancellationRequested();
        if (!catalog.IsSuccess) return (null, TemplateBindingFailure.CatalogReadFailed);

        // Product support must never break a tie between two declarations of the same identity.
        TemplateDefinition? match = null;
        foreach (TemplateDefinition template in catalog.Templates)
        {
            if (template.Identity != identity) continue;
            if (match is not null) return (null, TemplateBindingFailure.DuplicateTemplate);
            match = template;
        }

        if (match is null) return (null, TemplateBindingFailure.TemplateNotFound);
        HashSet<string> products = new(StringComparer.Ordinal);
        foreach (string id in match.SupportedProductIds)
        {
            if (!products.Add(id)) return (null, TemplateBindingFailure.DuplicateProduct);
        }

        if (!products.Contains(product.Value)) return (null, TemplateBindingFailure.UnsupportedProduct);
        return (new TemplateProviderBinding(module, provider, match, product), null);
    }
}
