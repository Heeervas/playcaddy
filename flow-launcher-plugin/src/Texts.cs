using System.Globalization;

namespace PlayCaddy.FlowPlugin;

/// <summary>The words this plugin shows.</summary>
public sealed record Texts(
    string Installed,
    string NotInstalled,
    string NotPlayed,
    string Launch,
    string OpenDetails,
    string OpenFullscreen,
    string AddFavorite,
    string RemoveFavorite,
    string NoResults,
    string NoResultsHint,
    string OpenFailed)
{
    public static readonly Texts Spanish = new(
        "Instalado", "No instalado", "Sin jugar", "Jugar", "Abrir detalles en Escritorio", "Abrir en pantalla completa",
        "Añadir a favoritos", "Quitar de favoritos", "No hay juegos que coincidan",
        "Filtros: !fav, !installed", "No se pudo abrir PlayCaddy. ¿Está instalado?");

    public static readonly Texts English = new(
        "Installed", "Not installed", "Not played", "Launch game", "Open details in Desktop", "Open in Fullscreen",
        "Add to favorites", "Remove from favorites", "No matching games",
        "Filters: !fav, !installed", "Could not open PlayCaddy. Is it installed?");

    /// <param name="language">"es", "en", or anything else to follow the interface language.</param>
    public static Texts For(string? language, CultureInfo culture) =>
        (language is "es" or "en" ? language : culture.TwoLetterISOLanguageName) == "es" ? Spanish : English;
}
