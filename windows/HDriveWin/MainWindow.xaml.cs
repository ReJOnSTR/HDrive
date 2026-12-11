using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using System.Threading;
using Windows.ApplicationModel.DataTransfer;
using Windows.Data.Pdf;
using Windows.Media.Core;
using Windows.Storage;
using Windows.Storage.Streams;
using Windows.Storage.Pickers;
using Microsoft.UI;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using HDriveWin.Models;
using HDriveWin.Services;
using HDriveWin.Views;

namespace HDriveWin;

public sealed partial class MainWindow : Window
{
    private readonly ObservableCollection<FileItem> _items = new();
    private readonly List<FileItem> _allItems = new();
    private readonly ObservableCollection<string> _breadcrumbs = new();

    private string _currentPath = "";
    private CancellationTokenSource? _searchCancellation;
    private List<FileItem>? _deepSearchItems;
    private readonly System.Collections.Concurrent.ConcurrentDictionary<string, (DateTime CachedAt, List<FileItem> Items)> _folderSearchCache = new();
    private readonly Stack<(int HistoryIndex, string Query, List<FileItem>? DeepItems)> _searchRestoreStack = new();
    private (int HistoryIndex, string Query, List<FileItem>? DeepItems)? _pendingSearchRestore;
    private bool _suppressNextSearchTrigger;
    private readonly List<string> _history = new();
    private int _historyIndex = -1;

    private FileItem? _selectedItem;

    public enum SortField
    {
        Name,
        Date,
        Size,
        Type
    }

    private SortField _sortField = SortField.Name;
    private bool _sortAscending = true;
    private bool _foldersFirst = true;

    public MainWindow()
    {
        try
        {
            this.InitializeComponent();
            ((FrameworkElement)Content).SizeChanged += (_, args) => {
                var compact = args.NewSize.Width < 1000;
                NavView.PaneDisplayMode = compact ? NavigationViewPaneDisplayMode.LeftCompact : NavigationViewPaneDisplayMode.Left;
                SearchBox.Width = compact ? Math.Max(140, args.NewSize.Width * 0.24) : 240;
                if (PreviewPane != null) PreviewPane.Width = Math.Max(200, Math.Min(280, args.NewSize.Width * 0.27));
            };
        }
        catch (Exception ex)
        {
            App.LogCrash("MainWindow.InitializeComponent", ex);
            throw;
        }

        try
        {
            SetupTitleBar();
        }
        catch (Exception ex)
        {
            App.LogCrash("MainWindow.SetupTitleBar", ex);
        }

        try
        {
            FileGridView.ItemsSource = _items;
            FileGridViewMedium.ItemsSource = _items;
            FileListView.ItemsSource = _items;
            PathBreadcrumbBar.ItemsSource = _breadcrumbs;

            // Görünüm ve sıralama ayarlarını ilk sekme açılmadan önce yükle
            LoadViewSettings();

            // Başlangıç sekmesi oluştur
            CreateInitialTab();
        }
        catch (Exception ex)
        {
            App.LogCrash("MainWindow.TabAndItemsSetup", ex);
        }

        try
        {
            if (this.Content is FrameworkElement rootElement)
            {
                // Klavyeden Explorer Kısayolları (Ctrl+C, Ctrl+X, Ctrl+V, F2, Alt+Enter, Ctrl+A, Ctrl+T, Ctrl+W, Delete, Esc)
                rootElement.KeyDown += (s, e) =>
                {
                    var isCtrl = Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(Windows.System.VirtualKey.Control)
                        .HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);
                    var isAlt = Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(Windows.System.VirtualKey.Menu)
                        .HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);

                    var focused = Microsoft.UI.Xaml.Input.FocusManager.GetFocusedElement(this.Content.XamlRoot);
                    var isTypingInBox = focused is TextBox || focused is AutoSuggestBox || focused is PasswordBox || _items.Any(i => i.IsEditing);

                    if (isCtrl)
                    {
                        if (e.Key == Windows.System.VirtualKey.A && !isTypingInBox)
                        {
                            e.Handled = true;
                            SelectAll_Click(s, new RoutedEventArgs());
                        }
                        else if (e.Key == Windows.System.VirtualKey.C && !isTypingInBox)
                        {
                            e.Handled = true;
                            CopySelectedItemsToClipboard();
                        }
                        else if (e.Key == Windows.System.VirtualKey.X && !isTypingInBox)
                        {
                            e.Handled = true;
                            CutSelectedItemsToClipboard();
                        }
                        else if (e.Key == Windows.System.VirtualKey.V && !isTypingInBox)
                        {
                            e.Handled = true;
                            _ = PasteFromClipboardAsync();
                        }
                        else if (e.Key == Windows.System.VirtualKey.T)
                        {
                            OpenNewTab("");
                            e.Handled = true;
                        }
                        else if (e.Key == Windows.System.VirtualKey.W)
                        {
                            CloseCurrentTab();
                            e.Handled = true;
                        }
                    }
                    else if (isAlt && e.Key == Windows.System.VirtualKey.Enter && !isTypingInBox)
                    {
                        e.Handled = true;
                        _ = ShowPropertiesAsync(GetSelectedItems().FirstOrDefault() ?? _selectedItem);
                    }
                    else if (isAlt && e.Key == Windows.System.VirtualKey.P)
                    {
                        e.Handled = true;
                        TogglePreviewPane();
                    }
                    else if (e.Key == Windows.System.VirtualKey.Space && !isTypingInBox)
                    {
                        e.Handled = true;
                        TogglePreviewPane();
                    }
                    else if (e.Key == Windows.System.VirtualKey.F2 && !isTypingInBox)
                    {
                        e.Handled = true;
                        BeginInlineRename(GetSelectedItems().FirstOrDefault() ?? _selectedItem);
                    }
                    else if (e.Key == Windows.System.VirtualKey.Delete && !isTypingInBox)
                    {
                        var items = GetSelectedItems();
                        if (items.Count > 0)
                        {
                            e.Handled = true;
                            ContextDelete_Click(s, new RoutedEventArgs());
                        }
                    }
                    else if (e.Key == Windows.System.VirtualKey.Escape && !isTypingInBox)
                    {
                        ClearSelection();
                    }
                };
            }
        }
        catch (Exception ex)
        {
            App.LogCrash("MainWindow.KeyDownSetup", ex);
        }

        try
        {
            // Canlı Harici Uygulama Düzenleme (In-Place Edit Auto-Sync) Dinleyicisi
            LiveEditWatcherService.Instance.FileAutoSynced += (s, e) =>
            {
                DispatcherQueue?.TryEnqueue(async () =>
                {
                    if (e.Success)
                    {
                        if (StatusConnectionText != null)
                        {
                            StatusConnectionText.Text = $"Düzenleme kaydedildi: {e.FileName}";
                        }
                        if (e.RemoteDirectory == _currentPath)
                        {
                            await LoadDirectoryAsync(_currentPath);
                        }
                    }
                    else
                    {
                        if (StatusConnectionText != null)
                        {
                            StatusConnectionText.Text = $"Düzenleme kaydedilemedi: {e.FileName}";
                        }
                    }
                });
            };
        }
        catch (Exception ex)
        {
            App.LogCrash("MainWindow.LiveEditWatcherSetup", ex);
        }

        try
        {
            TransferListView.ItemsSource = TransferManager.Instance.Items;
            TransferManager.Instance.Items.CollectionChanged += (s, e) =>
            {
                DispatcherQueue?.TryEnqueue(() =>
                {
                    TransferEmptyState.Visibility = TransferManager.Instance.Items.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
                });
            };
            TransferManager.Instance.PropertyChanged += (s, e) =>
            {
                if (e.PropertyName == nameof(TransferManager.ActiveTransfersCount))
                {
                    DispatcherQueue?.TryEnqueue(() =>
                    {
                        var count = TransferManager.Instance.ActiveTransfersCount;
                        TransferButton.Label = count > 0 ? $"Transferler ({count})" : "Transferler";
                        if (count > 0)
                        {
                            TransferButtonIcon.Foreground = (Brush)App.Current.Resources["AccentFillColorDefaultBrush"];
                        }
                        else
                        {
                            TransferButtonIcon.ClearValue(FontIcon.ForegroundProperty);
                        }
                    });
                }
            };
        }
        catch (Exception ex)
        {
            App.LogCrash("MainWindow.TransferManagerSetup", ex);
        }

        DispatcherQueue?.TryEnqueue(() =>
        {
            try
            {
                LoadPinnedFolders();
            }
            catch (Exception ex)
            {
                App.LogCrash("MainWindow.LoadPinnedFolders", ex);
            }

            try
            {
                _ = RefreshStorageQuotaAsync();
            }
            catch (Exception ex)
            {
                App.LogCrash("MainWindow.RefreshStorageQuotaAsync", ex);
            }
        });

        try
        {
            NavView.SelectedItem = AllFilesNavItem;
        }
        catch (Exception ex)
        {
            App.LogCrash("MainWindow.NavViewSelection", ex);
        }

        this.Activated += MainWindow_Activated;
    }

    private bool _isFirstActivation = true;
    private SystemTrayService? _systemTray;

    private void MainWindow_Activated(object sender, WindowActivatedEventArgs args)
    {
        if (_isFirstActivation)
        {
            _isFirstActivation = false;
            TryApplyMicaBackdrop();
            try
            {
                var hwnd = WinRT.Interop.WindowNative.GetWindowHandle(this);
                _systemTray = new SystemTrayService(
                    hwnd,
                    onOpenWindow: () => DispatcherQueue?.TryEnqueue(() => this.Activate()),
                    onOpenSettings: () => DispatcherQueue?.TryEnqueue(() => OpenSettingsWindow()),
                    onExit: () => DispatcherQueue?.TryEnqueue(() =>
                    {
                        _systemTray?.Dispose();
                        Application.Current.Exit();
                    }));
                this.Closed += (_, _) => _systemTray?.Dispose();
            }
            catch (Exception ex)
            {
                App.LogCrash("MainWindow.SystemTrayInit", ex);
            }
        }
        _systemTray?.UpdateTooltip();
    }

    private void TryApplyMicaBackdrop()
    {
        try
        {
            if (Microsoft.UI.Composition.SystemBackdrops.MicaController.IsSupported())
            {
                this.SystemBackdrop = new MicaBackdrop { Kind = Microsoft.UI.Composition.SystemBackdrops.MicaKind.Base };
            }
        }
        catch (Exception ex)
        {
            App.LogCrash("MainWindow.TryApplyMicaBackdrop", ex);
        }
    }

    #region Windows 11 Sekme (TabView) Yönetimi

    private string GetRootTitle()
    {
        var active = CloudreveManager.Instance.ActiveServer;
        if (active != null && !string.IsNullOrWhiteSpace(active.Name))
        {
            return active.Name;
        }
        return "Bulut Sürücüsü";
    }

    private string GetRootGlyph()
    {
        var active = CloudreveManager.Instance.ActiveServer;
        if (active != null && !string.IsNullOrWhiteSpace(active.GlyphIcon))
        {
            return active.GlyphIcon;
        }
        return "\uE753";
    }

    private void UpdateTabHeaders()
    {
        foreach (var item in ExplorerTabs.TabItems)
        {
            if (item is TabViewItem tab && tab.Tag is ExplorerTabState state)
            {
                if (string.IsNullOrEmpty(state.CurrentPath))
                {
                    var owner = CloudreveManager.Instance.Servers.FirstOrDefault(server => server.Id == state.ServerId);
                    tab.Header = owner?.Name ?? "Bulut Sürücüsü";
                    if (tab.IconSource is FontIconSource icon)
                    {
                        icon.Glyph = owner?.GlyphIcon ?? "\uE753";
                    }
                }
            }
        }
    }

    public void OpenNewTab(string path = "")
    {
        var state = new ExplorerTabState
        {
            ServerId = CloudreveManager.Instance.ActiveServer?.Id,
            CurrentPath = path,
            History = new List<string> { path },
            HistoryIndex = 0
        };
        var isRoot = string.IsNullOrEmpty(path);
        var folderName = isRoot ? GetRootTitle() : Path.GetFileName(path.TrimEnd('/'));

        var newTab = new TabViewItem
        {
            Header = folderName,
            IconSource = new FontIconSource
            {
                Glyph = isRoot ? GetRootGlyph() : "\uE8B7",
                Foreground = isRoot 
                    ? new SolidColorBrush(Windows.UI.Color.FromArgb(255, 0, 120, 212)) 
                    : new SolidColorBrush(Windows.UI.Color.FromArgb(255, 234, 163, 0))
            },
            Tag = state,
            IsClosable = true
        };
        ExplorerTabs.TabItems.Add(newTab);
        ExplorerTabs.SelectedItem = newTab;

        _currentPath = state.CurrentPath;
        _history.Clear();
        _history.AddRange(state.History);
        _historyIndex = state.HistoryIndex;

        UpdateNavigationButtons();
        UpdateBreadcrumbs(_currentPath);
        // Not: ExplorerTabs.SelectedItem = newTab tetiklendiğinde ExplorerTabs_SelectionChanged otomatik olarak LoadDirectoryAsync çağırır
    }

    public void CloseCurrentTab()
    {
        if (ExplorerTabs.SelectedItem is TabViewItem currentTab && ExplorerTabs.TabItems.Count > 1)
        {
            var index = ExplorerTabs.TabItems.IndexOf(currentTab);
            ExplorerTabs.TabItems.Remove(currentTab);
            var newIndex = Math.Clamp(index, 0, ExplorerTabs.TabItems.Count - 1);
            ExplorerTabs.SelectedIndex = newIndex;
        }
    }

    private void CreateInitialTab()
    {
        OpenNewTab("");
    }

    private void ExplorerTabs_AddTabButtonClick(TabView sender, object args)
    {
        OpenNewTab("");
    }

    private void ExplorerTabs_TabCloseRequested(TabView sender, TabViewTabCloseRequestedEventArgs args)
    {
        if (sender.TabItems.Count > 1)
        {
            var index = sender.TabItems.IndexOf(args.Tab);
            var isSelected = sender.SelectedItem is TabViewItem sel && sel == args.Tab;
            sender.TabItems.Remove(args.Tab);
            if (isSelected && sender.TabItems.Count > 0)
            {
                var newIndex = Math.Clamp(index, 0, sender.TabItems.Count - 1);
                sender.SelectedIndex = newIndex;
            }
        }
    }

    private void ExplorerTabs_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (ExplorerTabs.SelectedItem is TabViewItem tab && tab.Tag is ExplorerTabState state)
        {
            var accountChanged = false;
            if (state.ServerId != null)
            {
                var server = CloudreveManager.Instance.Servers.FirstOrDefault(s => s.Id == state.ServerId && s.IsConnected);
                if (server == null)
                {
                    ++_loadSessionId;
                    CloudreveManager.Instance.ClearActiveSelection();
                    _items.Clear(); _allItems.Clear(); ItemCountText.Text = "Hesabın bağlantısı kesildi";
                    LoadingRing.IsActive = false;
                    return;
                }
                accountChanged = CloudreveManager.Instance.ActiveServer?.Id != server.Id;
                if (accountChanged) CloudreveManager.Instance.SetActiveServer(server);
            }
            if (accountChanged || _currentPath != state.CurrentPath || _items.Count == 0)
            {
                _currentPath = state.CurrentPath;
                _history.Clear();
                _history.AddRange(state.History);
                _historyIndex = state.HistoryIndex;

                UpdateNavigationButtons();
                UpdateBreadcrumbs(_currentPath);
                _ = LoadDirectoryAsync(_currentPath);
            }
        }
    }

    #endregion

    private void SetupTitleBar()
    {
        try
        {
            ExtendsContentIntoTitleBar = true;
            if (CustomDragRegion != null)
            {
                SetTitleBar(CustomDragRegion);
            }
        }
        catch (Exception ex)
        {
            App.LogCrash("SetupTitleBar.SetTitleBar", ex);
        }

        try
        {
            var baseDir = AppContext.BaseDirectory;
            var iconPath = Path.Combine(baseDir, "app.ico");
            if (File.Exists(iconPath) && AppWindow != null)
            {
                AppWindow.SetIcon(iconPath);
            }
        }
        catch (Exception ex)
        {
            App.LogCrash("SetupTitleBar.SetIcon", ex);
        }
    }

    private async void NavigateToPath(string path, bool addToHistory = true)
    {
        _currentSidebarTag = "cloud";
        if (addToHistory && SearchBox != null && !string.IsNullOrWhiteSpace(SearchBox.Text))
        {
            _searchRestoreStack.Push((_historyIndex, SearchBox.Text, _deepSearchItems));
            _suppressNextSearchTrigger = true;
            _searchCancellation?.Cancel();
            _deepSearchItems = null;
            SearchBox.Text = "";
        }
        _currentPath = path;

        if (addToHistory)
        {
            if (_historyIndex < _history.Count - 1)
            {
                _history.RemoveRange(_historyIndex + 1, _history.Count - (_historyIndex + 1));
            }
            _history.Add(path);
            _historyIndex = _history.Count - 1;
        }

        // Aktif sekmenin başlığını ve durumunu güncelle
        if (ExplorerTabs.SelectedItem is TabViewItem currentTab && currentTab.Tag is ExplorerTabState state)
        {
            state.CurrentPath = path;
            state.History = new List<string>(_history);
            state.HistoryIndex = _historyIndex;
            var isRoot = string.IsNullOrEmpty(path);
            var folderName = isRoot ? GetRootTitle() : Path.GetFileName(path.TrimEnd('/'));
            currentTab.Header = folderName;
            currentTab.IconSource = new FontIconSource
            {
                Glyph = isRoot ? GetRootGlyph() : "\uE8B7",
                Foreground = isRoot 
                    ? new SolidColorBrush(Windows.UI.Color.FromArgb(255, 0, 120, 212)) 
                    : new SolidColorBrush(Windows.UI.Color.FromArgb(255, 234, 163, 0))
            };
        }

        UpdateNavigationButtons();
        UpdateBreadcrumbs(path);
        await LoadDirectoryAsync(path);
        if (_pendingSearchRestore is { } restore && restore.HistoryIndex == _historyIndex)
        {
            _pendingSearchRestore = null;
            _suppressNextSearchTrigger = true;
            _deepSearchItems = restore.DeepItems;
            if (SearchBox != null) SearchBox.Text = restore.Query;
            ApplySearchFilter(restore.Query);
        }
    }

    private void UpdateNavigationButtons()
    {
        BackButton.IsEnabled = _historyIndex > 0 || _currentSidebarTag != "cloud";
        ForwardButton.IsEnabled = _historyIndex < _history.Count - 1 && _currentSidebarTag == "cloud";
        UpButton.IsEnabled = !string.IsNullOrEmpty(_currentPath) || _currentSidebarTag != "cloud";
    }

    private void UpdateBreadcrumbs(string path)
    {
        _breadcrumbs.Clear();
        _breadcrumbs.Add(GetRootTitle());

        var parts = path.Split(new[] { '/' }, StringSplitOptions.RemoveEmptyEntries);
        foreach (var part in parts)
        {
            _breadcrumbs.Add(part);
        }
    }

    private int _loadSessionId = 0;

    private async Task LoadDirectoryAsync(string path)
    {
        _searchCancellation?.Cancel();
        _deepSearchItems = null;
        var sessionId = ++_loadSessionId;
        try
        {
            if (LoadingRing != null) LoadingRing.IsActive = true;

            var config = CloudreveManager.Instance.ActiveServer;
            if (config == null)
            {
                _allItems.Clear();
                _items.Clear();
                if (LoadingRing != null) LoadingRing.IsActive = false;
                if (ItemCountText != null) ItemCountText.Text = "Bağlı sunucu yok";
                return;
            }

            if (ExplorerTabs.SelectedItem is TabViewItem selected && selected.Tag is ExplorerTabState tabState && tabState.ServerId == null)
                tabState.ServerId = config.Id;
            var client = new WebDAVClient(config);
            var list = await client.ListDirectoryAsync(path);

            // Eğer başka bir gezinme başladıysa bu eski isteğin sonucunu yoksay
            if (sessionId != _loadSessionId || config.Id != CloudreveManager.Instance.ActiveServer?.Id || !config.IsConnected) return;

            _allItems.Clear();
            var uniqueList = list.GroupBy(x => x.Path, StringComparer.OrdinalIgnoreCase)
                                 .Select(g => g.First())
                                 .ToList();

            var tags = OrganizationService.Instance.GetAllTags(config);
            var folderColors = OrganizationService.Instance.GetAllFolderColors(config);
            foreach (var item in uniqueList)
            {
                var clean = item.Path.Trim('/');
                if (tags.TryGetValue(clean, out var tagColor))
                {
                    item.TagColor = tagColor;
                }
                if (item.IsDirectory && folderColors.TryGetValue(clean, out var folderColor))
                {
                    item.FolderColor = folderColor;
                }
            }

            _allItems.AddRange(uniqueList);

            ApplySearchFilter(SearchBox?.Text ?? "");

            if (ItemCountText != null) ItemCountText.Text = $"{_items.Count} öğe";

            _ = RefreshStorageQuotaAsync();
            _ = LoadThumbnailsForDirectoryAsync(uniqueList, config, sessionId);
        }
        catch (Exception ex)
        {
            App.LogCrash("MainWindow.LoadDirectoryAsync", ex);
            if (sessionId == _loadSessionId && ItemCountText != null) ItemCountText.Text = "Klasör yüklenemedi: " + ex.Message;
        }
        finally
        {
            if (sessionId == _loadSessionId && LoadingRing != null) LoadingRing.IsActive = false;
        }
    }

    private async Task LoadThumbnailsForDirectoryAsync(List<FileItem> items, ServerConfig config, int sessionId)
    {
        var candidates = items.Where(i => !i.IsDirectory && (!string.IsNullOrEmpty(i.ThumbnailUrl) || (i.IsImage && i.Size > 0 && i.Size <= 15 * 1024 * 1024))).Take(40).ToList();
        if (candidates.Count == 0) return;

        var client = new WebDAVClient(config);
        foreach (var item in candidates)
        {
            if (sessionId != _loadSessionId || config.Id != CloudreveManager.Instance.ActiveServer?.Id) return;

            try
            {
                if (!string.IsNullOrEmpty(item.ThumbnailUrl) && Uri.TryCreate(item.ThumbnailUrl, UriKind.Absolute, out var thumbUri))
                {
                    DispatcherQueue?.TryEnqueue(() =>
                    {
                        if (sessionId != _loadSessionId) return;
                        try
                        {
                            item.ThumbnailImage = new Microsoft.UI.Xaml.Media.Imaging.BitmapImage(thumbUri) { DecodePixelWidth = 96 };
                        }
                        catch { }
                    });
                    continue;
                }

                if (item.IsImage)
                {
                    var localPath = await client.DownloadFileToCacheAsync(item.Path, item.Name, item.ContentType);
                    if (!string.IsNullOrEmpty(localPath) && File.Exists(localPath))
                    {
                        DispatcherQueue?.TryEnqueue(() =>
                        {
                            if (sessionId != _loadSessionId) return;
                            try
                            {
                                item.ThumbnailImage = new Microsoft.UI.Xaml.Media.Imaging.BitmapImage(new Uri(localPath)) { DecodePixelWidth = 96 };
                            }
                            catch { }
                        });
                    }
                }
            }
            catch { }
        }
    }

    private void ApplySearchFilter(string query)
    {
        _items.Clear();
        var trimmed = query.Trim();

        var filtered = string.IsNullOrEmpty(trimmed)
            ? (IEnumerable<FileItem>)_allItems
            : (_deepSearchItems ?? _allItems).Where(i => i.Name.Contains(trimmed, StringComparison.CurrentCultureIgnoreCase));
        if (string.IsNullOrEmpty(trimmed)) filtered = _deepSearchItems ?? _allItems;

        var sorted = filtered.OrderBy(item => _foldersFirst && !item.IsDirectory ? 1 : 0);

        IOrderedEnumerable<FileItem> ordered = _sortField switch
        {
            SortField.Date => _sortAscending
                ? sorted.ThenBy(i => i.ModifiedDate ?? DateTime.MinValue)
                : sorted.ThenByDescending(i => i.ModifiedDate ?? DateTime.MinValue),
            SortField.Size => _sortAscending
                ? sorted.ThenBy(i => i.Size)
                : sorted.ThenByDescending(i => i.Size),
            SortField.Type => _sortAscending
                ? sorted.ThenBy(i => i.TypeDescription, StringComparer.CurrentCultureIgnoreCase)
                : sorted.ThenByDescending(i => i.TypeDescription, StringComparer.CurrentCultureIgnoreCase),
            _ => _sortAscending
                ? sorted.ThenBy(i => i.Name, StringComparer.CurrentCultureIgnoreCase)
                : sorted.ThenByDescending(i => i.Name, StringComparer.CurrentCultureIgnoreCase)
        };

        foreach (var item in ordered)
        {
            _items.Add(item);
        }

        ItemCountText.Text = _items.Count == 0 ? (string.IsNullOrEmpty(trimmed) ? "Klasör boş" : "Sonuç bulunamadı") : $"{_items.Count} öğe";
    }

    private async void FileItem_Clicked(object sender, ItemClickEventArgs e)
    {
        if (e.ClickedItem is FileItem item)
        {
            _selectedItem = item;
            UpdatePreviewPane(item);
        }
    }

    private async void FileList_DoubleTapped(object sender, DoubleTappedRoutedEventArgs e)
    {
        e.Handled = true;
        FileItem? item = null;
        if (e.OriginalSource is FrameworkElement fe && fe.DataContext is FileItem fi)
        {
            item = fi;
        }
        else
        {
            item = _selectedItem ?? (sender as ListViewBase)?.SelectedItem as FileItem;
        }

        if (item != null)
        {
            await HandleOpenItemAsync(item);
        }
    }

    private async void Item_DoubleTapped(object sender, DoubleTappedRoutedEventArgs e)
    {
        e.Handled = true;
        if (sender is FrameworkElement fe && fe.DataContext is FileItem item)
        {
            _selectedItem = item;
            await HandleOpenItemAsync(item);
        }
    }

    private void Item_Tapped(object sender, TappedRoutedEventArgs e)
    {
        if (sender is FrameworkElement fe && fe.DataContext is FileItem item)
        {
            _selectedItem = item;
            UpdatePreviewPane(item);
        }
    }

    private void FileList_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        var selectedList = GetSelectedItems();
        if (selectedList.Count == 1)
        {
            _selectedItem = selectedList[0];
            _lastSelectedTime = DateTime.Now;
            UpdatePreviewPane(_selectedItem);
        }
        else if (selectedList.Count > 1)
        {
            _selectedItem = selectedList.Last();
            UpdatePreviewPaneForMultipleItems(selectedList);
        }
        else
        {
            _selectedItem = null;
            UpdatePreviewPane(null);
        }
        UpdateItemCountStatus(selectedList);
    }

    private void FileArea_Tapped(object sender, TappedRoutedEventArgs e)
    {
        if (e.OriginalSource == sender || 
            (e.OriginalSource is FrameworkElement fe && fe.DataContext is not FileItem && fe is not Button && fe is not AppBarButton))
        {
            ClearSelection();
        }
    }

    private void ClearSelection()
    {
        var container = GetActiveItemContainer();
        if (container != null)
        {
            container.SelectedItems.Clear();
            container.SelectedItem = null;
        }
        _selectedItem = null;
        UpdatePreviewPane(null);
        UpdateItemCountStatus();
    }

    private void UpdateItemCountStatus(List<FileItem>? selectedItems = null)
    {
        var total = _items.Count;
        selectedItems ??= GetSelectedItems();
        if (selectedItems.Count > 1)
        {
            long totalSize = selectedItems.Where(i => !i.IsDirectory).Sum(i => i.Size);
            string formattedSize = FormatByteSize(totalSize);
            ItemCountText.Text = $"{total} öğe  |  {selectedItems.Count} öğe seçildi ({formattedSize})";
        }
        else if (selectedItems.Count == 1)
        {
            var item = selectedItems[0];
            ItemCountText.Text = $"{total} öğe  |  1 öğe seçildi ({(item.IsDirectory ? "Klasör" : item.FormattedSize)})";
        }
        else
        {
            ItemCountText.Text = $"{total} öğe";
        }
    }

    private static string FormatByteSize(long bytes)
    {
        if (bytes < 1024) return $"{bytes} B";
        if (bytes < 1024 * 1024) return $"{(bytes / 1024.0):F1} KB";
        if (bytes < 1024 * 1024 * 1024) return $"{(bytes / (1024.0 * 1024.0)):F1} MB";
        return $"{(bytes / (1024.0 * 1024.0 * 1024.0)):F2} GB";
    }

    private void UpdatePreviewPaneForMultipleItems(List<FileItem> selectedItems)
    {
        if (PreviewPane == null || PreviewPane.Visibility != Visibility.Visible) return;

        if (PreviewEmptyState != null) PreviewEmptyState.Visibility = Visibility.Collapsed;
        if (PreviewContentState != null) PreviewContentState.Visibility = Visibility.Visible;

        PreviewFileName.Text = $"{selectedItems.Count} Öğe Seçildi";
        PreviewTypeBadge.Text = "Çoklu Seçim";
        long totalSize = selectedItems.Where(i => !i.IsDirectory).Sum(i => i.Size);
        PreviewSizeText.Text = FormatByteSize(totalSize);

        StopPreviewMediaPlayer();
        ResetRichPreviewViews();
        if (PreviewIconContainer != null) PreviewIconContainer.Visibility = Visibility.Visible;
        if (PreviewIconImage != null) PreviewIconImage.Visibility = Visibility.Collapsed;
        if (PreviewIcon != null)
        {
            PreviewIcon.Visibility = Visibility.Visible;
            PreviewIcon.Glyph = "\uE8B3";
        }
    }

    private async void FileList_KeyDown(object sender, KeyRoutedEventArgs e)
    {
        var focused = this.Content?.XamlRoot != null
            ? Microsoft.UI.Xaml.Input.FocusManager.GetFocusedElement(this.Content.XamlRoot)
            : null;
        if (e.OriginalSource is TextBox || focused is TextBox || focused is AutoSuggestBox || focused is PasswordBox || _items.Any(i => i.IsEditing))
        {
            return;
        }

        var isCtrl = Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(Windows.System.VirtualKey.Control)
            .HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);

        if (isCtrl && e.Key == Windows.System.VirtualKey.A)
        {
            e.Handled = true;
            SelectAll_Click(sender, new RoutedEventArgs());
        }
        else if (e.Key == Windows.System.VirtualKey.Escape)
        {
            e.Handled = true;
            ClearSelection();
        }
        else if (e.Key == Windows.System.VirtualKey.Enter && _selectedItem != null)
        {
            e.Handled = true;
            await HandleOpenItemAsync(_selectedItem);
        }
        else if (e.Key == Windows.System.VirtualKey.F2 && _selectedItem != null)
        {
            e.Handled = true;
            BeginInlineRename(_selectedItem);
        }
        else if (e.Key == Windows.System.VirtualKey.Delete)
        {
            var items = GetSelectedItems();
            if (items.Count > 0)
            {
                e.Handled = true;
                ContextDelete_Click(sender, new RoutedEventArgs());
            }
        }
        else if (!isCtrl && (e.Key >= Windows.System.VirtualKey.A && e.Key <= Windows.System.VirtualKey.Z ||
                             e.Key >= Windows.System.VirtualKey.Number0 && e.Key <= Windows.System.VirtualKey.Number9))
        {
            char c = (char)e.Key;
            if (e.Key >= Windows.System.VirtualKey.A && e.Key <= Windows.System.VirtualKey.Z)
            {
                c = (char)('a' + (e.Key - Windows.System.VirtualKey.A));
            }
            else if (e.Key >= Windows.System.VirtualKey.Number0 && e.Key <= Windows.System.VirtualKey.Number9)
            {
                c = (char)('0' + (e.Key - Windows.System.VirtualKey.Number0));
            }
            HandleTypeToSelect(c);
            e.Handled = true;
        }
    }

    private async Task HandleOpenItemAsync(FileItem item)
    {
        if (item.IsDirectory)
        {
            NavigateToPath(item.Path);
        }
        else
        {
            await OpenFileAsync(item);
        }
    }

    private async Task OpenFileAsync(FileItem item)
    {
        try
        {
            LoadingRing.IsActive = true;
            var config = CloudreveManager.Instance.ActiveServer;
            if (config == null) return;
            OrganizationService.Instance.AddRecent(config, item.Path, item.Name, item.IsDirectory, item.Size);
            var client = new WebDAVClient(config);

            var localPath = await client.DownloadFileToCacheAsync(item.Path, item.Name, item.ContentType);
            LoadingRing.IsActive = false;

            if (!string.IsNullOrEmpty(localPath) && File.Exists(localPath))
            {
                // Windows varsayılan uygulamasıyla aç (Örn: Word, Adobe Acrobat/Edge, VLC vb.)
                try
                {
                    Process.Start(new ProcessStartInfo
                    {
                        FileName = localPath,
                        UseShellExecute = true
                    });

                    // Canlı Harici Düzenleme Takibi: Harici programda Ctrl+S yapıldığında Cloudreve'e otomatik geri yükle
                    LiveEditWatcherService.Instance.WatchFile(localPath, item.Path, _currentPath, config);
                }
                catch (Exception ex)
                {
                    Debug.WriteLine($"Failed to open with default app: {ex.Message}");
                    Process.Start(new ProcessStartInfo
                    {
                        FileName = "explorer.exe",
                        Arguments = $"/select,\"{localPath}\"",
                        UseShellExecute = true
                    });

                    LiveEditWatcherService.Instance.WatchFile(localPath, item.Path, _currentPath, config);
                }
            }
        }
        catch (Exception ex)
        {
            Debug.WriteLine($"OpenFileAsync error: {ex.Message}");
        }
        finally
        {
            LoadingRing.IsActive = false;
        }
    }

    private void BackButton_Click(object sender, RoutedEventArgs e)
    {
        if (_currentSidebarTag != "cloud")
        {
            _currentSidebarTag = "cloud";
            NavView.SelectedItem = AllFilesNavItem;
            NavigateToPath(_currentPath, addToHistory: false);
            return;
        }
        if (_historyIndex > 0)
        {
            _historyIndex--;
            if (_searchRestoreStack.Count > 0 && _searchRestoreStack.Peek().HistoryIndex == _historyIndex)
            {
                _pendingSearchRestore = _searchRestoreStack.Pop();
            }
            NavigateToPath(_history[_historyIndex], addToHistory: false);
        }
    }

    private void ForwardButton_Click(object sender, RoutedEventArgs e)
    {
        if (_historyIndex < _history.Count - 1)
        {
            _historyIndex++;
            NavigateToPath(_history[_historyIndex], addToHistory: false);
        }
    }

    private void UpButton_Click(object sender, RoutedEventArgs e)
    {
        if (_currentSidebarTag != "cloud")
        {
            _currentSidebarTag = "cloud";
            NavView.SelectedItem = AllFilesNavItem;
            NavigateToPath(_currentPath, addToHistory: false);
            return;
        }
        if (string.IsNullOrEmpty(_currentPath)) return;
        var clean = _currentPath.TrimEnd('/');
        var lastSlash = clean.LastIndexOf('/');
        if (lastSlash >= 0)
        {
            NavigateToPath(clean.Substring(0, lastSlash));
        }
        else
        {
            NavigateToPath("");
        }
    }

    private void PathBreadcrumbBar_ItemClicked(BreadcrumbBar sender, BreadcrumbBarItemClickedEventArgs args)
    {
        if (_currentSidebarTag != "cloud")
        {
            if (args.Index == 0)
            {
                _currentSidebarTag = "cloud";
                NavView.SelectedItem = AllFilesNavItem;
                NavigateToPath(_currentPath, addToHistory: false);
            }
            return;
        }
        if (args.Index == 0)
        {
            NavigateToPath("");
        }
        else
        {
            var parts = _breadcrumbs.Skip(1).Take(args.Index);
            var targetPath = string.Join("/", parts);
            NavigateToPath(targetPath);
        }
    }

    public enum ExplorerViewMode
    {
        Large,
        Medium,
        Details
    }

    public class ViewSettingsModel
    {
        public ExplorerViewMode ViewMode { get; set; } = ExplorerViewMode.Large;
        public bool ShowPreviewPane { get; set; } = false;
        public SortField SortBy { get; set; } = SortField.Name;
        public bool SortAscending { get; set; } = true;
        public bool FoldersFirst { get; set; } = true;
        public double ColDateWidth { get; set; } = 180;
        public double ColTypeWidth { get; set; } = 140;
        public double ColSizeWidth { get; set; } = 100;
        public bool ShowColDate { get; set; } = true;
        public bool ShowColType { get; set; } = true;
        public bool ShowColSize { get; set; } = true;
    }

    private ExplorerViewMode _currentViewMode = ExplorerViewMode.Large;

    private double _colDateWidth = 180;
    private double _colTypeWidth = 140;
    private double _colSizeWidth = 100;
    private bool _showColDate = true;
    private bool _showColType = true;
    private bool _showColSize = true;

    private bool _isResizingColumn = false;
    private string _resizingColumnName = "";
    private double _resizeStartX = 0;
    private double _resizeStartWidth = 0;

    private string _typeToSelectQuery = "";
    private DispatcherTimer? _typeToSelectTimer;

    private string GetViewSettingsFilePath()
    {
        var dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "HDrive");
        Directory.CreateDirectory(dir);
        return Path.Combine(dir, "view_settings.json");
    }

    private void LoadViewSettings()
    {
        try
        {
            var filePath = GetViewSettingsFilePath();
            if (File.Exists(filePath))
            {
                var json = File.ReadAllText(filePath).Trim();
                var settings = System.Text.Json.JsonSerializer.Deserialize<ViewSettingsModel>(json);
                if (settings != null)
                {
                    _sortField = settings.SortBy;
                    _sortAscending = settings.SortAscending;
                    _foldersFirst = settings.FoldersFirst;
                    _colDateWidth = settings.ColDateWidth > 0 ? settings.ColDateWidth : 180;
                    _colTypeWidth = settings.ColTypeWidth > 0 ? settings.ColTypeWidth : 140;
                    _colSizeWidth = settings.ColSizeWidth > 0 ? settings.ColSizeWidth : 100;
                    _showColDate = settings.ShowColDate;
                    _showColType = settings.ShowColType;
                    _showColSize = settings.ShowColSize;
                    ApplyColumnWidths();
                    ApplyViewMode(settings.ViewMode, save: false);
                    SetPreviewPaneVisibility(settings.ShowPreviewPane, save: false);
                    UpdateSortMenuChecks();
                    return;
                }
            }
        }
        catch (Exception ex)
        {
            App.LogCrash("MainWindow.LoadViewSettings", ex);
        }
        ApplyColumnWidths();
        ApplyViewMode(ExplorerViewMode.Large, save: false);
        SetPreviewPaneVisibility(false, save: false);
        UpdateSortMenuChecks();
    }

    private void SaveCurrentSettings()
    {
        try
        {
            var settings = new ViewSettingsModel
            {
                ViewMode = _currentViewMode,
                ShowPreviewPane = (PreviewPane?.Visibility == Visibility.Visible),
                SortBy = _sortField,
                SortAscending = _sortAscending,
                FoldersFirst = _foldersFirst,
                ColDateWidth = _colDateWidth,
                ColTypeWidth = _colTypeWidth,
                ColSizeWidth = _colSizeWidth,
                ShowColDate = _showColDate,
                ShowColType = _showColType,
                ShowColSize = _showColSize
            };
            var filePath = GetViewSettingsFilePath();
            var json = System.Text.Json.JsonSerializer.Serialize(settings, new System.Text.Json.JsonSerializerOptions { WriteIndented = true });
            File.WriteAllText(filePath, json);
        }
        catch (Exception ex)
        {
            App.LogCrash("MainWindow.SaveCurrentSettings", ex);
        }
    }

    private void TogglePreviewPane()
    {
        var isVisible = PreviewPane.Visibility == Visibility.Visible;
        SetPreviewPaneVisibility(!isVisible, save: true);
    }

    private void SetPreviewPaneVisibility(bool visible, bool save = true)
    {
        if (PreviewPane == null) return;
        PreviewPane.Visibility = visible ? Visibility.Visible : Visibility.Collapsed;
        if (PreviewPaneToggle != null) PreviewPaneToggle.IsChecked = visible;
        if (visible)
        {
            UpdatePreviewPane(_selectedItem);
        }
        if (save)
        {
            SaveCurrentSettings();
        }
    }

    private void ApplyViewMode(ExplorerViewMode mode, bool save = true)
    {
        _currentViewMode = mode;
        if (FileGridView != null) FileGridView.Visibility = (mode == ExplorerViewMode.Large) ? Visibility.Visible : Visibility.Collapsed;
        if (FileGridViewMedium != null) FileGridViewMedium.Visibility = (mode == ExplorerViewMode.Medium) ? Visibility.Visible : Visibility.Collapsed;
        if (FileListView != null) FileListView.Visibility = (mode == ExplorerViewMode.Details) ? Visibility.Visible : Visibility.Collapsed;

        if (ViewLargeItem != null) ViewLargeItem.IsChecked = (mode == ExplorerViewMode.Large);
        if (ViewMediumItem != null) ViewMediumItem.IsChecked = (mode == ExplorerViewMode.Medium);
        if (ViewDetailsItem != null) ViewDetailsItem.IsChecked = (mode == ExplorerViewMode.Details);

        if (save)
        {
            SaveCurrentSettings();
        }
    }

    private void ViewLarge_Click(object sender, RoutedEventArgs e)
    {
        ApplyViewMode(ExplorerViewMode.Large);
    }

    private void ViewMedium_Click(object sender, RoutedEventArgs e)
    {
        ApplyViewMode(ExplorerViewMode.Medium);
    }

    private void ViewDetails_Click(object sender, RoutedEventArgs e)
    {
        ApplyViewMode(ExplorerViewMode.Details);
    }

    private void SortByName_Click(object sender, RoutedEventArgs e)
    {
        _sortField = SortField.Name;
        UpdateSortMenuChecks();
        ApplySearchFilter(SearchBox.Text);
        SaveCurrentSettings();
    }

    private void SortByDate_Click(object sender, RoutedEventArgs e)
    {
        _sortField = SortField.Date;
        UpdateSortMenuChecks();
        ApplySearchFilter(SearchBox.Text);
        SaveCurrentSettings();
    }

    private void SortBySize_Click(object sender, RoutedEventArgs e)
    {
        _sortField = SortField.Size;
        UpdateSortMenuChecks();
        ApplySearchFilter(SearchBox.Text);
        SaveCurrentSettings();
    }

    private void SortByType_Click(object sender, RoutedEventArgs e)
    {
        _sortField = SortField.Type;
        UpdateSortMenuChecks();
        ApplySearchFilter(SearchBox.Text);
        SaveCurrentSettings();
    }

    private void SortAscending_Click(object sender, RoutedEventArgs e)
    {
        _sortAscending = true;
        UpdateSortMenuChecks();
        ApplySearchFilter(SearchBox.Text);
        SaveCurrentSettings();
    }

    private void SortDescending_Click(object sender, RoutedEventArgs e)
    {
        _sortAscending = false;
        UpdateSortMenuChecks();
        ApplySearchFilter(SearchBox.Text);
        SaveCurrentSettings();
    }

    private void HeaderSortByName_Click(object sender, RoutedEventArgs e)
    {
        if (_sortField == SortField.Name) _sortAscending = !_sortAscending;
        else { _sortField = SortField.Name; _sortAscending = true; }
        UpdateSortMenuChecks();
        ApplySearchFilter(SearchBox.Text);
        SaveCurrentSettings();
    }

    private void HeaderSortByDate_Click(object sender, RoutedEventArgs e)
    {
        if (_sortField == SortField.Date) _sortAscending = !_sortAscending;
        else { _sortField = SortField.Date; _sortAscending = true; }
        UpdateSortMenuChecks();
        ApplySearchFilter(SearchBox.Text);
        SaveCurrentSettings();
    }

    private void HeaderSortByType_Click(object sender, RoutedEventArgs e)
    {
        if (_sortField == SortField.Type) _sortAscending = !_sortAscending;
        else { _sortField = SortField.Type; _sortAscending = true; }
        UpdateSortMenuChecks();
        ApplySearchFilter(SearchBox.Text);
        SaveCurrentSettings();
    }

    private void HeaderSortBySize_Click(object sender, RoutedEventArgs e)
    {
        if (_sortField == SortField.Size) _sortAscending = !_sortAscending;
        else { _sortField = SortField.Size; _sortAscending = true; }
        UpdateSortMenuChecks();
        ApplySearchFilter(SearchBox.Text);
        SaveCurrentSettings();
    }

    private void UpdateSortMenuChecks()
    {
        if (SortByNameItem != null) SortByNameItem.IsChecked = (_sortField == SortField.Name);
        if (SortByDateItem != null) SortByDateItem.IsChecked = (_sortField == SortField.Date);
        if (SortBySizeItem != null) SortBySizeItem.IsChecked = (_sortField == SortField.Size);
        if (SortByTypeItem != null) SortByTypeItem.IsChecked = (_sortField == SortField.Type);
        if (SortAscItem != null) SortAscItem.IsChecked = _sortAscending;
        if (SortDescItem != null) SortDescItem.IsChecked = !_sortAscending;

        var arrowGlyph = _sortAscending ? "\uE70E" : "\uE70D";
        if (SortNameArrow != null)
        {
            SortNameArrow.Visibility = (_sortField == SortField.Name) ? Visibility.Visible : Visibility.Collapsed;
            SortNameArrow.Glyph = arrowGlyph;
        }
        if (SortDateArrow != null)
        {
            SortDateArrow.Visibility = (_sortField == SortField.Date) ? Visibility.Visible : Visibility.Collapsed;
            SortDateArrow.Glyph = arrowGlyph;
        }
        if (SortTypeArrow != null)
        {
            SortTypeArrow.Visibility = (_sortField == SortField.Type) ? Visibility.Visible : Visibility.Collapsed;
            SortTypeArrow.Glyph = arrowGlyph;
        }
        if (SortSizeArrow != null)
        {
            SortSizeArrow.Visibility = (_sortField == SortField.Size) ? Visibility.Visible : Visibility.Collapsed;
            SortSizeArrow.Glyph = arrowGlyph;
        }
    }

    #region Tablo Sütun Boyutlandırma & Otomatik Sığdırma (Windows 11 Explorer Uyumu)

    private void ApplyColumnWidths()
    {
        try
        {
            if (ColHeaderDate != null) ColHeaderDate.Width = _showColDate ? new GridLength(_colDateWidth) : new GridLength(0);
            if (ColHeaderType != null) ColHeaderType.Width = _showColType ? new GridLength(_colTypeWidth) : new GridLength(0);
            if (ColHeaderSize != null) ColHeaderSize.Width = _showColSize ? new GridLength(_colSizeWidth) : new GridLength(0);

            if (ColSplitterDateCol != null) ColSplitterDateCol.Width = _showColDate ? new GridLength(6) : new GridLength(0);
            if (ColSplitterTypeCol != null) ColSplitterTypeCol.Width = _showColType ? new GridLength(6) : new GridLength(0);
            if (ColSplitterSizeCol != null) ColSplitterSizeCol.Width = _showColSize ? new GridLength(6) : new GridLength(0);

            if (BtnHeaderDate != null) BtnHeaderDate.Visibility = _showColDate ? Visibility.Visible : Visibility.Collapsed;
            if (BtnHeaderType != null) BtnHeaderType.Visibility = _showColType ? Visibility.Visible : Visibility.Collapsed;
            if (BtnHeaderSize != null) BtnHeaderSize.Visibility = _showColSize ? Visibility.Visible : Visibility.Collapsed;

            if (BorderSplitterDate != null) BorderSplitterDate.Visibility = _showColDate ? Visibility.Visible : Visibility.Collapsed;
            if (BorderSplitterType != null) BorderSplitterType.Visibility = _showColType ? Visibility.Visible : Visibility.Collapsed;
            if (BorderSplitterSize != null) BorderSplitterSize.Visibility = _showColSize ? Visibility.Visible : Visibility.Collapsed;

            FileItem.SharedColDateWidth = _showColDate ? new GridLength(_colDateWidth) : new GridLength(0);
            FileItem.SharedColTypeWidth = _showColType ? new GridLength(_colTypeWidth) : new GridLength(0);
            FileItem.SharedColSizeWidth = _showColSize ? new GridLength(_colSizeWidth) : new GridLength(0);

            FileItem.SharedColDateVisibility = _showColDate ? Visibility.Visible : Visibility.Collapsed;
            FileItem.SharedColTypeVisibility = _showColType ? Visibility.Visible : Visibility.Collapsed;
            FileItem.SharedColSizeVisibility = _showColSize ? Visibility.Visible : Visibility.Collapsed;

            foreach (var item in _items)
            {
                item.NotifyColumnSettingsChanged();
            }
        }
        catch { }
    }

    [DllImport("user32.dll")]
    private static extern IntPtr LoadCursor(IntPtr hInstance, int lpCursorName);

    [DllImport("user32.dll")]
    private static extern IntPtr SetCursor(IntPtr hCursor);

    private const int IDC_SIZEWE = 32644;
    private const int IDC_ARROW = 32512;

    private static readonly PropertyInfo? _protectedCursorProp =
        typeof(UIElement).GetProperty("ProtectedCursor", BindingFlags.Instance | BindingFlags.NonPublic | BindingFlags.Public);

    private void SetElementCursor(FrameworkElement fe, bool isResize)
    {
        try
        {
            if (isResize)
            {
                var cursor = Microsoft.UI.Input.InputSystemCursor.Create(Microsoft.UI.Input.InputSystemCursorShape.SizeWestEast);
                _protectedCursorProp?.SetValue(fe, cursor);
                SetCursor(LoadCursor(IntPtr.Zero, IDC_SIZEWE));
            }
            else
            {
                _protectedCursorProp?.SetValue(fe, null);
                SetCursor(LoadCursor(IntPtr.Zero, IDC_ARROW));
            }
        }
        catch { }
    }

    private void Splitter_PointerEntered(object sender, PointerRoutedEventArgs e)
    {
        if (sender is FrameworkElement fe)
        {
            SetElementCursor(fe, true);
        }
    }

    private void Splitter_PointerExited(object sender, PointerRoutedEventArgs e)
    {
        if (sender is FrameworkElement fe)
        {
            SetElementCursor(fe, false);
        }
    }

    private void Splitter_PointerPressed(object sender, PointerRoutedEventArgs e)
    {
        if (sender is FrameworkElement fe && fe.Tag is string colName)
        {
            _isResizingColumn = true;
            _resizingColumnName = colName;
            var pt = e.GetCurrentPoint(this.Content).Position;
            _resizeStartX = pt.X;

            if (colName == "Date") _resizeStartWidth = _colDateWidth;
            else if (colName == "Type") _resizeStartWidth = _colTypeWidth;
            else if (colName == "Size") _resizeStartWidth = _colSizeWidth;

            fe.CapturePointer(e.Pointer);
            e.Handled = true;
        }
    }

    private void Splitter_PointerMoved(object sender, PointerRoutedEventArgs e)
    {
        if (_isResizingColumn && sender is FrameworkElement fe)
        {
            var pt = e.GetCurrentPoint(this.Content).Position;
            double delta = pt.X - _resizeStartX;

            if (_resizingColumnName == "Date")
            {
                _colDateWidth = Math.Max(80, _resizeStartWidth - delta);
                ApplyColumnWidths();
            }
            else if (_resizingColumnName == "Type")
            {
                _colTypeWidth = Math.Max(70, _resizeStartWidth - delta);
                ApplyColumnWidths();
            }
            else if (_resizingColumnName == "Size")
            {
                _colSizeWidth = Math.Max(60, _resizeStartWidth - delta);
                ApplyColumnWidths();
            }
            e.Handled = true;
        }
    }

    private void Splitter_PointerReleased(object sender, PointerRoutedEventArgs e)
    {
        if (_isResizingColumn && sender is FrameworkElement fe)
        {
            _isResizingColumn = false;
            fe.ReleasePointerCapture(e.Pointer);
            SetElementCursor(fe, false);
            SaveCurrentSettings();
            e.Handled = true;
        }
    }

    private void Splitter_DoubleTapped(object sender, DoubleTappedRoutedEventArgs e)
    {
        if (sender is FrameworkElement fe && fe.Tag is string colName)
        {
            AutoFitColumn(colName);
            e.Handled = true;
        }
    }

    private void AutoFitColumn(string colName)
    {
        if (colName == "Date") _colDateWidth = 180;
        else if (colName == "Type") _colTypeWidth = 140;
        else if (colName == "Size") _colSizeWidth = 100;
        ApplyColumnWidths();
        SaveCurrentSettings();
    }

    private void AutoFitAllColumns()
    {
        _colDateWidth = 180;
        _colTypeWidth = 140;
        _colSizeWidth = 100;
        ApplyColumnWidths();
        SaveCurrentSettings();
    }

    private void ResetColumnWidths()
    {
        _colDateWidth = 180;
        _colTypeWidth = 140;
        _colSizeWidth = 100;
        _showColDate = true;
        _showColType = true;
        _showColSize = true;
        ApplyColumnWidths();
        SaveCurrentSettings();
    }

    private void Header_RightTapped(object sender, RightTappedRoutedEventArgs e)
    {
        var menu = new MenuFlyout();

        var dateItem = new ToggleMenuFlyoutItem { Text = "Değiştirilme Tarihi", IsChecked = _showColDate };
        dateItem.Click += (s, args) =>
        {
            _showColDate = !_showColDate;
            ApplyColumnWidths();
            SaveCurrentSettings();
        };
        menu.Items.Add(dateItem);

        var typeItem = new ToggleMenuFlyoutItem { Text = "Tür", IsChecked = _showColType };
        typeItem.Click += (s, args) =>
        {
            _showColType = !_showColType;
            ApplyColumnWidths();
            SaveCurrentSettings();
        };
        menu.Items.Add(typeItem);

        var sizeItem = new ToggleMenuFlyoutItem { Text = "Boyut", IsChecked = _showColSize };
        sizeItem.Click += (s, args) =>
        {
            _showColSize = !_showColSize;
            ApplyColumnWidths();
            SaveCurrentSettings();
        };
        menu.Items.Add(sizeItem);

        menu.Items.Add(new MenuFlyoutSeparator());

        var autoFitItem = new MenuFlyoutItem { Text = "Tüm sütunları sığdır" };
        autoFitItem.Click += (s, args) => { AutoFitAllColumns(); };
        menu.Items.Add(autoFitItem);

        var resetItem = new MenuFlyoutItem { Text = "Varsayılan sütun boyutları" };
        resetItem.Click += (s, args) => { ResetColumnWidths(); };
        menu.Items.Add(resetItem);

        menu.ShowAt(sender as FrameworkElement, e.GetPosition(sender as UIElement));
    }

    private void HandleTypeToSelect(char c)
    {
        _typeToSelectTimer?.Stop();
        _typeToSelectQuery += char.ToLowerInvariant(c);

        var match = _items.FirstOrDefault(i => i.Name.StartsWith(_typeToSelectQuery, StringComparison.OrdinalIgnoreCase));
        if (match != null)
        {
            _selectedItem = match;
            if (_currentViewMode == ExplorerViewMode.Details)
            {
                FileListView.SelectedItem = match;
                FileListView.ScrollIntoView(match);
            }
            else if (_currentViewMode == ExplorerViewMode.Medium)
            {
                FileGridViewMedium.SelectedItem = match;
                FileGridViewMedium.ScrollIntoView(match);
            }
            else
            {
                FileGridView.SelectedItem = match;
                FileGridView.ScrollIntoView(match);
            }
        }

        _typeToSelectTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };
        _typeToSelectTimer.Tick += (s, e) =>
        {
            _typeToSelectQuery = "";
            _typeToSelectTimer?.Stop();
        };
        _typeToSelectTimer.Start();
    }

    #endregion

    private void PreviewPaneToggle_Click(object sender, RoutedEventArgs e)
    {
        TogglePreviewPane();
    }

    private void ClosePreviewPane_Click(object sender, RoutedEventArgs e)
    {
        SetPreviewPaneVisibility(false, save: true);
    }

    private string? _previewMediaPath;
    private string? _previewContentPath;

    private static bool IsPlayableMediaExtension(string name)
    {
        var ext = Path.GetExtension(name)?.ToLowerInvariant() ?? "";
        return ext is ".mp4" or ".mov" or ".m4v" or ".wmv" or ".avi" or ".mkv" or ".webm" or ".mp3" or ".m4a" or ".wav" or ".aac" or ".flac";
    }

    private static bool IsImagePreviewExtension(string name)
    {
        var ext = Path.GetExtension(name)?.ToLowerInvariant() ?? "";
        return ext is ".jpg" or ".jpeg" or ".png" or ".gif" or ".bmp" or ".webp" or ".ico" or ".tiff" or ".tif";
    }

    private static bool IsTextPreviewExtension(string name)
    {
        var ext = Path.GetExtension(name)?.ToLowerInvariant() ?? "";
        return ext is ".txt" or ".md" or ".json" or ".xml" or ".yaml" or ".yml" or ".csv" or ".log"
            or ".cs" or ".swift" or ".ts" or ".tsx" or ".js" or ".jsx" or ".py" or ".html" or ".htm"
            or ".css" or ".sql" or ".ini" or ".conf" or ".sh" or ".bat" or ".ps1" or ".xaml" or ".csproj";
    }

    private static bool IsPdfPreviewExtension(string name)
    {
        return string.Equals(Path.GetExtension(name), ".pdf", StringComparison.OrdinalIgnoreCase);
    }

    private void StopPreviewMediaPlayer()
    {
        _previewMediaPath = null;
        if (PreviewVideoPlayer != null)
        {
            PreviewVideoPlayer.MediaPlayer?.Pause();
            PreviewVideoPlayer.Source = null;
            PreviewVideoPlayer.Visibility = Visibility.Collapsed;
        }
    }

    private void ResetRichPreviewViews()
    {
        _previewContentPath = null;
        if (PreviewTextBorder != null) PreviewTextBorder.Visibility = Visibility.Collapsed;
        if (PreviewTextScroll != null) PreviewTextScroll.Visibility = Visibility.Collapsed;
        if (PreviewTextContent != null) PreviewTextContent.Text = "";
        if (PreviewPdfScroll != null) PreviewPdfScroll.Visibility = Visibility.Collapsed;
        if (PreviewPdfPages != null) PreviewPdfPages.ItemsSource = null;
        if (PreviewImage != null)
        {
            PreviewImage.Source = null;
            PreviewImage.Visibility = Visibility.Collapsed;
        }
    }

    private async Task LoadRichPreviewAsync(FileItem item)
    {
        var srv = CloudreveManager.Instance.ActiveServer;
        if (srv == null) return;
        var targetPath = item.Path;
        _previewContentPath = targetPath;
        try
        {
            var client = new WebDAVClient(srv);
            var localPath = await client.DownloadFileToCacheAsync(item.Path, item.Name, item.ContentType);
            if (_previewContentPath != targetPath || string.IsNullOrEmpty(localPath) || !File.Exists(localPath)) return;

            if (IsImagePreviewExtension(item.Name))
            {
                DispatcherQueue.TryEnqueue(() =>
                {
                    if (_previewContentPath != targetPath || PreviewImage == null) return;
                    if (PreviewIconContainer != null) PreviewIconContainer.Visibility = Visibility.Collapsed;
                    PreviewImage.Source = new Microsoft.UI.Xaml.Media.Imaging.BitmapImage(new Uri(localPath));
                    PreviewImage.Visibility = Visibility.Visible;
                });
            }
            else if (IsTextPreviewExtension(item.Name))
            {
                var info = new FileInfo(localPath);
                string text;
                if (info.Length > 200 * 1024)
                {
                    using var reader = new StreamReader(localPath);
                    var buffer = new char[200 * 1024];
                    var read = await reader.ReadAsync(buffer, 0, buffer.Length);
                    text = new string(buffer, 0, read) + "\n\n... (devamı dosya açılarak görüntülenebilir)";
                }
                else
                {
                    text = await File.ReadAllTextAsync(localPath);
                }

                DispatcherQueue.TryEnqueue(() =>
                {
                    if (_previewContentPath != targetPath || PreviewTextContent == null || PreviewTextBorder == null) return;
                    if (PreviewIconContainer != null) PreviewIconContainer.Visibility = Visibility.Collapsed;
                    PreviewTextContent.Text = text;
                    PreviewTextBorder.Visibility = Visibility.Visible;
                    if (PreviewTextScroll != null) PreviewTextScroll.Visibility = Visibility.Visible;
                });
            }
            else if (IsPdfPreviewExtension(item.Name))
            {
                var storageFile = await StorageFile.GetFileFromPathAsync(localPath);
                var pdfDoc = await PdfDocument.LoadFromFileAsync(storageFile);
                var maxPages = Math.Min((int)pdfDoc.PageCount, 25);
                var streams = new List<InMemoryRandomAccessStream>(maxPages);
                for (uint i = 0; i < maxPages; i++)
                {
                    if (_previewContentPath != targetPath) break;
                    using var page = pdfDoc.GetPage(i);
                    var stream = new InMemoryRandomAccessStream();
                    await page.RenderToStreamAsync(stream);
                    stream.Seek(0);
                    streams.Add(stream);
                }
                if (_previewContentPath != targetPath) return;

                DispatcherQueue.TryEnqueue(async () =>
                {
                    if (_previewContentPath != targetPath || PreviewPdfPages == null || PreviewPdfScroll == null) return;
                    var bitmaps = new List<Microsoft.UI.Xaml.Media.Imaging.BitmapImage>(streams.Count);
                    foreach (var s in streams)
                    {
                        var bmp = new Microsoft.UI.Xaml.Media.Imaging.BitmapImage();
                        await bmp.SetSourceAsync(s);
                        bitmaps.Add(bmp);
                        s.Dispose();
                    }
                    if (_previewContentPath != targetPath) return;
                    if (PreviewIconContainer != null) PreviewIconContainer.Visibility = Visibility.Collapsed;
                    PreviewPdfPages.ItemsSource = bitmaps;
                    PreviewPdfScroll.Visibility = Visibility.Visible;
                });
            }
        }
        catch (Exception ex)
        {
            Debug.WriteLine($"LoadRichPreviewAsync error: {ex.Message}");
        }
    }

    private async Task LoadPreviewMediaAsync(FileItem item)
    {
        var srv = CloudreveManager.Instance.ActiveServer;
        if (srv == null || PreviewVideoPlayer == null) return;
        var targetPath = item.Path;
        _previewMediaPath = targetPath;
        try
        {
            var client = new WebDAVClient(srv);
            var localPath = await client.DownloadFileToCacheAsync(item.Path, item.Name, item.ContentType);
            if (_previewMediaPath != targetPath || string.IsNullOrEmpty(localPath) || !File.Exists(localPath)) return;

            DispatcherQueue.TryEnqueue(() =>
            {
                if (_previewMediaPath != targetPath || PreviewVideoPlayer == null) return;
                if (PreviewIconContainer != null) PreviewIconContainer.Visibility = Visibility.Collapsed;
                PreviewVideoPlayer.Source = MediaSource.CreateFromUri(new Uri(localPath));
                PreviewVideoPlayer.Visibility = Visibility.Visible;
                PreviewVideoPlayer.MediaPlayer?.Play();
            });
        }
        catch (Exception ex)
        {
            Debug.WriteLine($"LoadPreviewMediaAsync error: {ex.Message}");
        }
    }

    private void UpdatePreviewPane(FileItem? item)
    {
        if (PreviewPane == null || PreviewPane.Visibility != Visibility.Visible) return;

        StopPreviewMediaPlayer();
        ResetRichPreviewViews();

        if (item == null)
        {
            if (PreviewEmptyState != null) PreviewEmptyState.Visibility = Visibility.Visible;
            if (PreviewContentState != null) PreviewContentState.Visibility = Visibility.Collapsed;
            return;
        }

        if (PreviewEmptyState != null) PreviewEmptyState.Visibility = Visibility.Collapsed;
        if (PreviewContentState != null) PreviewContentState.Visibility = Visibility.Visible;

        PreviewFileName.Text = item.Name;
        PreviewTypeBadge.Text = item.TypeDescription;
        PreviewSizeText.Text = item.FormattedSize;

        if (PreviewIconContainer != null) PreviewIconContainer.Visibility = Visibility.Visible;

        if (item.IconImage != null)
        {
            PreviewIconImage.Source = item.IconImage;
            PreviewIconImage.Visibility = Visibility.Visible;
            PreviewIcon.Visibility = Visibility.Collapsed;
        }
        else
        {
            PreviewIconImage.Visibility = Visibility.Collapsed;
            PreviewIcon.Visibility = Visibility.Visible;
            PreviewIcon.Glyph = item.GlyphIcon;
            PreviewIcon.Foreground = item.IconBrush;
        }

        if (!item.IsDirectory && IsPlayableMediaExtension(item.Name))
        {
            _ = LoadPreviewMediaAsync(item);
        }
        else if (!item.IsDirectory && (IsImagePreviewExtension(item.Name) || IsTextPreviewExtension(item.Name) || IsPdfPreviewExtension(item.Name)))
        {
            _ = LoadRichPreviewAsync(item);
        }
    }


    private async void RefreshButton_Click(object sender, RoutedEventArgs e)
    {
        await LoadDirectoryAsync(_currentPath);
    }

    private async void NewFolderButton_Click(object sender, RoutedEventArgs e)
    {
        var inputTextBox = new TextBox { PlaceholderText = "Klasör Adı" };
        var dialog = new ContentDialog
        {
            Title = "Yeni Klasör Oluştur",
            Content = inputTextBox,
            PrimaryButtonText = "Oluştur",
            CloseButtonText = "İptal",
            DefaultButton = ContentDialogButton.Primary,
            XamlRoot = this.Content.XamlRoot
        };

        var result = await dialog.ShowAsync();
        if (result == ContentDialogResult.Primary && !string.IsNullOrWhiteSpace(inputTextBox.Text))
        {
            var folderName = inputTextBox.Text.Trim();
            var targetPath = _currentPath.TrimEnd('/') + "/" + folderName;

            var srv = CloudreveManager.Instance.ActiveServer;
            if (srv == null) return;
            var client = new WebDAVClient(srv);
            var success = await client.CreateFolderAsync(targetPath);
            if (success)
            {
                await LoadDirectoryAsync(_currentPath);
            }
        }
    }

    private async void UploadButton_Click(object sender, RoutedEventArgs e)
    {
        var picker = new FileOpenPicker();
        var hwnd = WinRT.Interop.WindowNative.GetWindowHandle(this);
        WinRT.Interop.InitializeWithWindow.Initialize(picker, hwnd);

        picker.ViewMode = PickerViewMode.List;
        picker.SuggestedStartLocation = PickerLocationId.Desktop;
        picker.FileTypeFilter.Add("*");

        var files = await picker.PickMultipleFilesAsync();
        if (files != null && files.Count > 0)
        {
            var server = CloudreveManager.Instance.ActiveServer;
            if (server == null) return;
            var client = new WebDAVClient(server);

            foreach (var file in files)
            {
                TransferManager.Instance.EnqueueUpload(file.Path, _currentPath, client);
            }
            TransferFlyout.ShowAt(TransferButton);
        }
    }

    private void SearchBox_TextChanged(AutoSuggestBox sender, AutoSuggestBoxTextChangedEventArgs args)
    {
        if (_suppressNextSearchTrigger)
        {
            _suppressNextSearchTrigger = false;
            return;
        }
        _searchCancellation?.Cancel();
        _deepSearchItems = null;
        ApplySearchFilter(sender.Text);
        if (!string.IsNullOrWhiteSpace(sender.Text))
        {
            _ = PerformDeepSearchAsync(sender.Text);
        }
    }

    private void SearchBox_LostFocus(object sender, RoutedEventArgs e)
    {
        // The query remains active while the user selects or opens a result.
    }


    private async void SwitchToRemoteServer(string serverId)
    {
        var target = CloudreveManager.Instance.Servers.FirstOrDefault(s => s.Id == serverId);
        if (target != null)
        {
            CloudreveManager.Instance.SetActiveServer(target);
            UpdateSidebar();
            UpdateTabHeaders();
            var existingTab = ExplorerTabs.TabItems.OfType<TabViewItem>()
                .FirstOrDefault(tab => tab.Tag is ExplorerTabState state && state.ServerId == target.Id);
            if (existingTab != null) ExplorerTabs.SelectedItem = existingTab;
            else OpenNewTab("");
            UpdateBreadcrumbs(_currentPath);
            _ = RefreshStorageQuotaAsync();
            await LoadDirectoryAsync(_currentPath);
        }
    }

    private async void NavView_ItemInvoked(NavigationView sender, NavigationViewItemInvokedEventArgs args)
    {
        if (args.IsSettingsInvoked)
        {
            await OpenSettingsDialogAsync();
        }
        else if (args.InvokedItemContainer is NavigationViewItem item)
        {
            if (item.Tag is string tag)
            {
                if (tag == "cloud")
                {
                    _currentSidebarTag = "cloud";
                    NavigateToPath("");
                }
                else if (tag == "recents")
                {
                    if (_currentSidebarTag == "recents")
                    {
                        _currentSidebarTag = "cloud";
                        NavView.SelectedItem = AllFilesNavItem;
                        NavigateToPath(_currentPath, addToHistory: false);
                    }
                    else
                    {
                        _currentSidebarTag = "recents";
                        LoadRecentsView();
                    }
                }
                else if (tag.StartsWith("tag:"))
                {
                    if (_currentSidebarTag == tag)
                    {
                        _currentSidebarTag = "cloud";
                        NavView.SelectedItem = AllFilesNavItem;
                        NavigateToPath(_currentPath, addToHistory: false);
                    }
                    else
                    {
                        var colorHex = tag.Substring("tag:".Length);
                        _currentSidebarTag = tag;
                        LoadTaggedView(colorHex);
                    }
                }
                else if (tag.StartsWith("server:"))
                {
                    _currentSidebarTag = "cloud";
                    var serverId = tag.Substring("server:".Length);
                    SwitchToRemoteServer(serverId);
                }
                else if (tag == "add_server")
                {
                    OpenSettingsWindow();
                }
                else if (tag.StartsWith("pinned:"))
                {
                    var pinnedPath = tag.Substring("pinned:".Length);
                    var pinned = _pinnedFolders.FirstOrDefault(p => p.Path.Equals(pinnedPath, StringComparison.OrdinalIgnoreCase));
                    if (pinned != null && !pinned.IsDirectory)
                    {
                        var dummy = new FileItem { Name = pinned.Name, Path = pinned.Path, IsDirectory = false };
                        await OpenFileAsync(dummy);
                    }
                    else
                    {
                        _currentSidebarTag = "cloud";
                        NavigateToPath(pinnedPath);
                    }
                }
            }
        }
    }

    private SettingsWindow? _settingsWindow;

    private void OpenSettingsWindow()
    {
        if (_settingsWindow != null)
        {
            _settingsWindow.Activate();
            return;
        }

        _settingsWindow = new SettingsWindow();
        _settingsWindow.SettingsSaved += async (s, e) =>
        {
            UpdateSidebar();
            UpdateTabHeaders();
            UpdateBreadcrumbs(_currentPath);
            await LoadDirectoryAsync(_currentPath);
        };
        _settingsWindow.Closed += async (s, e) =>
        {
            _settingsWindow = null;
            UpdateSidebar();
            UpdateTabHeaders();
            UpdateBreadcrumbs(_currentPath);
            await LoadDirectoryAsync(_currentPath);
        };
        _settingsWindow.Activate();
    }

    private Task OpenSettingsDialogAsync()
    {
        OpenSettingsWindow();
        return Task.CompletedTask;
    }

    private void FileItem_RightTapped(object sender, RightTappedRoutedEventArgs e)
    {
        if (e.OriginalSource is FrameworkElement element && element.DataContext is FileItem item)
        {
            _selectedItem = item;

            // Eğer sağ tıklanan öğe mevcut seçimde değilse seçimi bu öğe yap
            var container = GetActiveItemContainer();
            if (container != null && !container.SelectedItems.Contains(item))
            {
                container.SelectedItems.Clear();
                container.SelectedItem = item;
            }

            ContextPinItem.Visibility = Visibility.Visible;
            var selItems = GetSelectedItems();
            ContextFolderColorSubItem.Visibility = (item.IsDirectory || selItems.Any(i => i.IsDirectory))
                ? Visibility.Visible
                : Visibility.Collapsed;
            ContextBatchRenameItem.Visibility = selItems.Count > 1 ? Visibility.Visible : Visibility.Collapsed;
            ContextZipExtractItem.Visibility = (selItems.Count == 1 && !selItems[0].IsDirectory && selItems[0].Name.EndsWith(".zip", StringComparison.OrdinalIgnoreCase))
                ? Visibility.Visible
                : Visibility.Collapsed;
            if (IsFolderPinned(item.Path))
            {
                ContextPinItem.Text = "Kenar Çubuğundan Kaldır";
                ContextPinIcon.Glyph = "\uE77A";
            }
            else
            {
                ContextPinItem.Text = item.IsDirectory ? "Kenar Çubuğuna Sabitle" : "Favorilere Ekle";
                ContextPinIcon.Glyph = "\uE718";
            }
        }
    }

    private async void ContextOpen_Click(object sender, RoutedEventArgs e)
    {
        if (_selectedItem != null)
        {
            if (_selectedItem.IsDirectory)
                NavigateToPath(_selectedItem.Path);
            else
                await OpenFileAsync(_selectedItem);
        }
    }

    private void MoreMenuFlyout_Opening(object sender, object e)
    {
        if (CloudTrashMenuItem != null)
        {
            CloudTrashMenuItem.Visibility = CloudreveManager.Instance.ActiveServer?.Protocol == StorageProtocol.GoogleDrive
                ? Visibility.Visible
                : Visibility.Collapsed;
        }
    }

    private ListViewBase? GetActiveItemContainer()
    {
        if (FileListView.Visibility == Visibility.Visible) return FileListView;
        if (FileGridViewMedium.Visibility == Visibility.Visible) return FileGridViewMedium;
        if (FileGridView.Visibility == Visibility.Visible) return FileGridView;
        return null;
    }

    /// <summary>
    /// Aktif görünümdeki (Liste veya Izgara) tüm seçili öğeleri döner. Hiç seçim yoksa _selectedItem döner.
    /// </summary>
    private List<FileItem> GetSelectedItems()
    {
        var list = new List<FileItem>();
        if (FileListView.Visibility == Visibility.Visible && FileListView.SelectedItems != null)
        {
            list.AddRange(FileListView.SelectedItems.OfType<FileItem>());
        }
        else if (FileGridViewMedium.Visibility == Visibility.Visible && FileGridViewMedium.SelectedItems != null)
        {
            list.AddRange(FileGridViewMedium.SelectedItems.OfType<FileItem>());
        }
        else if (FileGridView.Visibility == Visibility.Visible && FileGridView.SelectedItems != null)
        {
            list.AddRange(FileGridView.SelectedItems.OfType<FileItem>());
        }

        if (list.Count == 0 && _selectedItem != null)
        {
            list.Add(_selectedItem);
        }
        return list;
    }

    private async void ContextDownload_Click(object sender, RoutedEventArgs e)
    {
        var itemsToDownload = GetSelectedItems().Where(i => !i.IsDirectory).ToList();
        if (itemsToDownload.Count == 0) return;

        var server = CloudreveManager.Instance.ActiveServer;
        if (server == null) return;
        var client = new WebDAVClient(server);

        if (itemsToDownload.Count == 1)
        {
            var item = itemsToDownload[0];
            var localName = client.LocalFileName(item.Path, item.Name, item.ContentType);
            var savePicker = new Windows.Storage.Pickers.FileSavePicker();
            savePicker.SuggestedStartLocation = Windows.Storage.Pickers.PickerLocationId.Downloads;
            savePicker.SuggestedFileName = localName;
            var ext = Path.GetExtension(localName);
            if (!string.IsNullOrEmpty(ext))
            {
                savePicker.FileTypeChoices.Add($"{ext.ToUpperInvariant().TrimStart('.')} Dosyası", new List<string> { ext });
            }
            savePicker.FileTypeChoices.Add("Tüm Dosyalar", new List<string> { "." });

            var hwnd = WinRT.Interop.WindowNative.GetWindowHandle(this);
            WinRT.Interop.InitializeWithWindow.Initialize(savePicker, hwnd);

            var file = await savePicker.PickSaveFileAsync();
            if (file != null)
            {
                TransferManager.Instance.EnqueueDownload(localName, item.Path, file.Path, client, item.Size);
                TransferFlyout.ShowAt(TransferButton);
            }
        }
        else
        {
            var folderPicker = new Windows.Storage.Pickers.FolderPicker();
            folderPicker.SuggestedStartLocation = Windows.Storage.Pickers.PickerLocationId.Downloads;
            folderPicker.FileTypeFilter.Add("*");

            var hwnd = WinRT.Interop.WindowNative.GetWindowHandle(this);
            WinRT.Interop.InitializeWithWindow.Initialize(folderPicker, hwnd);

            var folder = await folderPicker.PickSingleFolderAsync();
            if (folder != null)
            {
                var usedNames = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                foreach (var item in itemsToDownload)
                {
                    var localName = client.LocalFileName(item.Path, item.Name, item.ContentType);
                    var targetPath = WebDAVClient.UniquePath(Path.Combine(folder.Path, localName));
                    var ext = Path.GetExtension(localName);
                    var stem = string.IsNullOrEmpty(ext) ? localName : Path.GetFileNameWithoutExtension(localName);
                    var candidateName = Path.GetFileName(targetPath);
                    for (var n = 2; !usedNames.Add(candidateName); n++)
                    {
                        candidateName = $"{stem} ({n}){ext}";
                        targetPath = WebDAVClient.UniquePath(Path.Combine(folder.Path, candidateName));
                    }
                    TransferManager.Instance.EnqueueDownload(candidateName, item.Path, targetPath, client, item.Size);
                }
                TransferFlyout.ShowAt(TransferButton);
            }
        }
    }

    #region Yerinde Yeniden Adlandırma (Windows 11 File Explorer Birebir)

    private int _renameF2Cycle = 0;
    private DateTime _lastSelectedTime = DateTime.MinValue;
    private static readonly char[] InvalidFileNameChars = new[] { '/', '\\', ':', '*', '?', '"', '<', '>', '|' };

    private void ContextRename_Click(object sender, RoutedEventArgs e)
    {
        var item = GetSelectedItems().FirstOrDefault() ?? _selectedItem;
        if (item != null)
        {
            BeginInlineRename(item);
        }
    }

    private async void ContextBatchRename_Click(object sender, RoutedEventArgs e)
    {
        var targets = GetSelectedItems();
        if (targets.Count < 2 || CloudreveManager.Instance.ActiveServer == null) return;

        var modeBox = new ComboBox { Header = "Yöntem", SelectedIndex = 0, HorizontalAlignment = HorizontalAlignment.Stretch };
        modeBox.Items.Add("Bul ve Değiştir");
        modeBox.Items.Add("Ön Ek / Son Ek");
        modeBox.Items.Add("Sıralı Numaralandırma");

        var firstBox = new TextBox { Header = "Aranacak metin", PlaceholderText = "örn: eski" };
        var secondBox = new TextBox { Header = "Yeni metin", PlaceholderText = "örn: yeni" };
        var startNumBox = new NumberBox { Header = "Başlangıç Numarası", Value = 1, Minimum = 0, Maximum = 9999, SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Compact, Visibility = Visibility.Collapsed };
        var previewList = new ListView { Height = 190, SelectionMode = ListViewSelectionMode.None };
        var summaryText = new TextBlock { FontSize = 12, Opacity = 0.75 };

        string ComputeName(FileItem item, int idx)
        {
            var ext = item.IsDirectory ? "" : Path.GetExtension(item.Name);
            var stem = item.IsDirectory ? item.Name : Path.GetFileNameWithoutExtension(item.Name);
            return modeBox.SelectedIndex switch
            {
                0 => string.IsNullOrEmpty(firstBox.Text) ? item.Name : item.Name.Replace(firstBox.Text, secondBox.Text),
                1 => $"{firstBox.Text}{stem}{secondBox.Text}{ext}",
                2 => $"{(string.IsNullOrWhiteSpace(firstBox.Text) ? "Dosya" : firstBox.Text.Trim())}_{((int)startNumBox.Value + idx):D2}{ext}",
                _ => item.Name
            };
        }

        void RefreshPreview()
        {
            previewList.Items.Clear();
            int changed = 0;
            for (int i = 0; i < targets.Count; i++)
            {
                var next = ComputeName(targets[i], i).Trim();
                bool isChanged = !string.IsNullOrEmpty(next) && next != targets[i].Name;
                if (isChanged) changed++;

                var row = new Grid { ColumnSpacing = 8, Padding = new Thickness(4, 3, 4, 3) };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

                var oldTxt = new TextBlock { Text = targets[i].Name, TextTrimming = TextTrimming.CharacterEllipsis, Opacity = 0.7, FontSize = 12.5 };
                var arrow = new FontIcon { Glyph = "\uE72A", FontSize = 10, Opacity = 0.55, VerticalAlignment = VerticalAlignment.Center };
                var newTxt = new TextBlock { Text = next, TextTrimming = TextTrimming.CharacterEllipsis, FontSize = 12.5, FontWeight = isChanged ? Microsoft.UI.Text.FontWeights.SemiBold : Microsoft.UI.Text.FontWeights.Normal };

                Grid.SetColumn(oldTxt, 0);
                Grid.SetColumn(arrow, 1);
                Grid.SetColumn(newTxt, 2);
                row.Children.Add(oldTxt);
                row.Children.Add(arrow);
                row.Children.Add(newTxt);
                previewList.Items.Add(row);
            }
            summaryText.Text = $"{targets.Count} seçili öge · {changed} değişiklik uygulanacak";
        }

        modeBox.SelectionChanged += (_, _) =>
        {
            if (modeBox.SelectedIndex == 0)
            {
                firstBox.Header = "Aranacak metin"; firstBox.PlaceholderText = "örn: eski";
                secondBox.Header = "Yeni metin"; secondBox.PlaceholderText = "örn: yeni";
                secondBox.Visibility = Visibility.Visible; startNumBox.Visibility = Visibility.Collapsed;
            }
            else if (modeBox.SelectedIndex == 1)
            {
                firstBox.Header = "Ön ek"; firstBox.PlaceholderText = "örn: 2026_";
                secondBox.Header = "Son ek"; secondBox.PlaceholderText = "örn: _v2";
                secondBox.Visibility = Visibility.Visible; startNumBox.Visibility = Visibility.Collapsed;
            }
            else
            {
                firstBox.Header = "Temel ad"; firstBox.PlaceholderText = "örn: Belge";
                secondBox.Visibility = Visibility.Collapsed; startNumBox.Visibility = Visibility.Visible;
            }
            RefreshPreview();
        };
        firstBox.TextChanged += (_, _) => RefreshPreview();
        secondBox.TextChanged += (_, _) => RefreshPreview();
        startNumBox.ValueChanged += (_, _) => RefreshPreview();
        RefreshPreview();

        var inputGrid = new Grid { ColumnSpacing = 12 };
        inputGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        inputGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        Grid.SetColumn(firstBox, 0);
        Grid.SetColumn(secondBox, 1);
        Grid.SetColumn(startNumBox, 1);
        inputGrid.Children.Add(firstBox);
        inputGrid.Children.Add(secondBox);
        inputGrid.Children.Add(startNumBox);

        var rulesCard = new Border
        {
            CornerRadius = new CornerRadius(8),
            Padding = new Thickness(14),
            Background = (Microsoft.UI.Xaml.Media.Brush)Application.Current.Resources["CardBackgroundFillColorDefaultBrush"],
            BorderBrush = (Microsoft.UI.Xaml.Media.Brush)Application.Current.Resources["CardStrokeColorDefaultBrush"],
            BorderThickness = new Thickness(1),
            Child = new StackPanel { Spacing = 10, Children = { modeBox, inputGrid } }
        };

        var previewCard = new Border
        {
            CornerRadius = new CornerRadius(8),
            Padding = new Thickness(14),
            Background = (Microsoft.UI.Xaml.Media.Brush)Application.Current.Resources["CardBackgroundFillColorDefaultBrush"],
            BorderBrush = (Microsoft.UI.Xaml.Media.Brush)Application.Current.Resources["CardStrokeColorDefaultBrush"],
            BorderThickness = new Thickness(1),
            Child = new StackPanel
            {
                Spacing = 8,
                Children =
                {
                    new TextBlock { Text = "Önizleme (Mevcut Ad → Yeni Ad)", FontSize = 12, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, Opacity = 0.75 },
                    previewList
                }
            }
        };

        var panel = new StackPanel { Spacing = 12, Width = 520 };
        panel.Children.Add(summaryText);
        panel.Children.Add(rulesCard);
        panel.Children.Add(previewCard);

        var dialog = new ContentDialog
        {
            Title = "Toplu Yeniden Adlandır",
            Content = panel,
            PrimaryButtonText = "Yeniden Adlandır",
            CloseButtonText = "İptal",
            DefaultButton = ContentDialogButton.Primary,
            XamlRoot = Content.XamlRoot
        };

        if (await dialog.ShowAsync() != ContentDialogResult.Primary) return;

        var client = new WebDAVClient(CloudreveManager.Instance.ActiveServer);
        var cleanBase = _currentPath.Trim('/');
        int failures = 0;
        for (int i = 0; i < targets.Count; i++)
        {
            var newName = ComputeName(targets[i], i).Trim();
            if (string.IsNullOrEmpty(newName) || newName == targets[i].Name) continue;
            var destPath = string.IsNullOrEmpty(cleanBase) ? newName : $"{cleanBase}/{newName}";
            if (!await client.MoveAsync(targets[i].Path, destPath)) failures++;
        }

        await LoadDirectoryAsync(_currentPath);
        if (failures > 0) ShowStatusMessage($"{failures} öge yeniden adlandırılamadı.", isError: true);
    }

    private void ShowStatusMessage(string message, bool isError = false)
    {
        DispatcherQueue.TryEnqueue(() =>
        {
            if (SyncStatusText != null)
            {
                SyncStatusText.Text = message;
            }
        });
    }

    private async void ContextZipArchive_Click(object sender, RoutedEventArgs e)
    {
        var targets = GetSelectedItems();
        if (targets.Count == 0 || CloudreveManager.Instance.ActiveServer == null) return;

        var defaultName = targets.Count == 1
            ? Path.GetFileNameWithoutExtension(targets[0].Name) + ".zip"
            : $"Arsiv-{DateTimeOffset.UtcNow.ToUnixTimeSeconds()}.zip";

        var nameBox = new TextBox { Text = defaultName, Header = "Arşiv Adı" };
        var dialog = new ContentDialog
        {
            Title = "ZIP Olarak Arşivle",
            Content = nameBox,
            PrimaryButtonText = "Arşivle",
            CloseButtonText = "İptal",
            DefaultButton = ContentDialogButton.Primary,
            XamlRoot = Content.XamlRoot
        };
        if (await dialog.ShowAsync() != ContentDialogResult.Primary) return;

        var zipName = nameBox.Text.Trim();
        if (string.IsNullOrEmpty(zipName)) zipName = defaultName;
        if (!zipName.EndsWith(".zip", StringComparison.OrdinalIgnoreCase)) zipName += ".zip";

        var client = new WebDAVClient(CloudreveManager.Instance.ActiveServer);
        var tempRoot = Path.Combine(Path.GetTempPath(), "hdrive_zip_" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(tempRoot);
        try
        {
            ShowStatusMessage($"'{zipName}' hazırlanıyor...");
            var localPaths = await FileExportService.PrepareAsync(client, targets);
            var stageDir = Path.Combine(tempRoot, "stage");
            Directory.CreateDirectory(stageDir);
            foreach (var src in localPaths)
            {
                var dst = Path.Combine(stageDir, Path.GetFileName(src));
                if (Directory.Exists(src)) CopyDirectoryRecursive(src, dst);
                else if (File.Exists(src)) File.Copy(src, dst, true);
            }
            var zipPath = Path.Combine(tempRoot, zipName);
            System.IO.Compression.ZipFile.CreateFromDirectory(stageDir, zipPath);
            await client.UploadAsync(zipPath, _currentPath);
            await LoadDirectoryAsync(_currentPath);
            ShowStatusMessage($"'{zipName}' oluşturuldu.");
        }
        catch (Exception ex)
        {
            ShowStatusMessage($"ZIP arşivleme hatası: {ex.Message}", isError: true);
        }
        finally
        {
            try { Directory.Delete(tempRoot, true); } catch { }
        }
    }

    private static void CopyDirectoryRecursive(string sourceDir, string destDir)
    {
        Directory.CreateDirectory(destDir);
        foreach (var file in Directory.GetFiles(sourceDir))
            File.Copy(file, Path.Combine(destDir, Path.GetFileName(file)), true);
        foreach (var dir in Directory.GetDirectories(sourceDir))
            CopyDirectoryRecursive(dir, Path.Combine(destDir, Path.GetFileName(dir)));
    }

    private async void ContextZipExtract_Click(object sender, RoutedEventArgs e)
    {
        var item = GetSelectedItems().FirstOrDefault() ?? _selectedItem;
        if (item == null || item.IsDirectory || CloudreveManager.Instance.ActiveServer == null) return;

        var client = new WebDAVClient(CloudreveManager.Instance.ActiveServer);
        var tempRoot = Path.Combine(Path.GetTempPath(), "hdrive_unzip_" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(tempRoot);
        try
        {
            ShowStatusMessage($"'{item.Name}' çıkarılıyor...");
            var localZip = Path.Combine(tempRoot, item.Name);
            await client.DownloadToAsync(item.Path, localZip, allowResume: false);
            var extractDir = Path.Combine(tempRoot, "out");
            System.IO.Compression.ZipFile.ExtractToDirectory(localZip, extractDir, overwriteFiles: true);
            await UploadExtractedDirectoryAsync(client, extractDir, _currentPath);
            await LoadDirectoryAsync(_currentPath);
            ShowStatusMessage($"'{item.Name}' çıkarıldı.");
        }
        catch (Exception ex)
        {
            ShowStatusMessage($"ZIP çıkarma hatası: {ex.Message}", isError: true);
        }
        finally
        {
            try { Directory.Delete(tempRoot, true); } catch { }
        }
    }

    private static async Task UploadExtractedDirectoryAsync(WebDAVClient client, string localDir, string remoteBase)
    {
        var cleanBase = remoteBase.Trim('/');
        foreach (var file in Directory.GetFiles(localDir))
        {
            await client.UploadAsync(file, cleanBase);
        }
        foreach (var dir in Directory.GetDirectories(localDir))
        {
            var name = Path.GetFileName(dir);
            if (name == "__MACOSX") continue;
            var remoteSub = string.IsNullOrEmpty(cleanBase) ? name : $"{cleanBase}/{name}";
            await client.CreateFolderAsync(remoteSub);
            await UploadExtractedDirectoryAsync(client, dir, remoteSub);
        }
    }



    private void BeginInlineRename(FileItem? item)
    {
        if (item == null) return;

        _renameF2Cycle = 0;

        // Diğer tüm öğelerin düzenleme durumunu kapat ve eski adlarını koru
        foreach (var it in _items)
        {
            if (it != item && it.IsEditing)
            {
                it.IsEditing = false;
                it.EditingName = it.Name;
            }
        }

        item.EditingName = item.Name;
        item.IsEditing = true;

        // İlgili container'ı bul, görünür kıl ve odakla
        DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, () =>
        {
            var container = GetActiveItemContainer();
            if (container != null)
            {
                var itemContainer = container.ContainerFromItem(item) as DependencyObject;
                var textBox = FindVisualChild<TextBox>(itemContainer);
                if (textBox != null && textBox.Visibility == Visibility.Visible)
                {
                    FocusAndSelectRenameText(textBox, 0);
                }
            }
        });
    }

    private static T? FindVisualChild<T>(DependencyObject? parent) where T : DependencyObject
    {
        if (parent == null) return null;
        int count = VisualTreeHelper.GetChildrenCount(parent);
        for (int i = 0; i < count; i++)
        {
            var child = VisualTreeHelper.GetChild(parent, i);
            if (child is T typedChild) return typedChild;
            var desc = FindVisualChild<T>(child);
            if (desc != null) return desc;
        }
        return null;
    }

    private void InlineRenameTextBox_BeforeTextChanging(TextBox sender, TextBoxBeforeTextChangingEventArgs args)
    {
        // Windows Dosya Gezgini: Yasaklı dosya adı karakterlerinin yazılmasını engelle
        if (args.NewText.IndexOfAny(InvalidFileNameChars) >= 0)
        {
            args.Cancel = true;
        }
    }

    private void InlineRenameTextBox_Loaded(object sender, RoutedEventArgs e)
    {
        if (sender is TextBox textBox)
        {
            textBox.RegisterPropertyChangedCallback(UIElement.VisibilityProperty, (s, dp) =>
            {
                if (s is TextBox tb && tb.Visibility == Visibility.Visible)
                {
                    FocusAndSelectRenameText(tb, 0);
                }
            });

            if (textBox.Visibility == Visibility.Visible)
            {
                FocusAndSelectRenameText(textBox, 0);
            }
        }
    }

    private void FocusAndSelectRenameText(TextBox textBox, int cycle = 0)
    {
        DispatcherQueue.TryEnqueue(() =>
        {
            textBox.Focus(FocusState.Programmatic);
            var text = textBox.Text ?? "";
            var isDir = (textBox.DataContext as FileItem)?.IsDirectory ?? false;
            var dotIndex = text.LastIndexOf('.');

            if (isDir || dotIndex <= 0)
            {
                // Klasörler veya uzantısız/gizli dosyalar: her zaman tümünü seç
                textBox.SelectAll();
                _renameF2Cycle = 0;
            }
            else
            {
                // Windows 11 Dosya Gezgini F2 döngüsü:
                switch (cycle % 3)
                {
                    case 0:
                        // 1. Sadece dosya adı (uzantı hariç)
                        textBox.Select(0, dotIndex);
                        break;
                    case 1:
                        // 2. Tamamı (uzantı dahil)
                        textBox.SelectAll();
                        break;
                    case 2:
                        // 3. Sadece uzantı
                        textBox.Select(dotIndex + 1, text.Length - (dotIndex + 1));
                        break;
                }
                _renameF2Cycle = cycle % 3;
            }
        });
    }

    private async void InlineRenameTextBox_KeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (sender is TextBox textBox && textBox.DataContext is FileItem item)
        {
            if (e.Key == Windows.System.VirtualKey.Enter)
            {
                e.Handled = true;
                await CommitInlineRenameAsync(item, textBox.Text, textBox);
            }
            else if (e.Key == Windows.System.VirtualKey.Escape)
            {
                e.Handled = true;
                CancelInlineRename(item, textBox);
            }
            else if (e.Key == Windows.System.VirtualKey.F2)
            {
                e.Handled = true;
                FocusAndSelectRenameText(textBox, _renameF2Cycle + 1);
            }
            else if (e.Key == Windows.System.VirtualKey.Tab)
            {
                e.Handled = true;
                var isShift = Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(Windows.System.VirtualKey.Shift)
                    .HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);

                await CommitInlineRenameAsync(item, textBox.Text, textBox);

                // Windows Gezgini Tab standardı: Bir sonraki / önceki dosyayı yeniden adlandır
                var currentIdx = _items.IndexOf(item);
                if (currentIdx >= 0)
                {
                    int nextIdx = isShift ? currentIdx - 1 : currentIdx + 1;
                    if (nextIdx >= 0 && nextIdx < _items.Count)
                    {
                        var nextItem = _items[nextIdx];
                        _selectedItem = nextItem;
                        BeginInlineRename(nextItem);
                    }
                }
            }
        }
    }

    private async void InlineRenameTextBox_LostFocus(object sender, RoutedEventArgs e)
    {
        if (sender is TextBox textBox && textBox.DataContext is FileItem item && item.IsEditing)
        {
            await CommitInlineRenameAsync(item, textBox.Text, textBox);
        }
    }

    private void CancelInlineRename(FileItem item, TextBox? textBox = null)
    {
        item.IsEditing = false;
        item.EditingName = item.Name;
        RestoreFocusToActiveItem(item);
    }

    private async Task CommitInlineRenameAsync(FileItem item, string newNameText, TextBox? textBox = null)
    {
        if (!item.IsEditing) return;

        var raw = newNameText ?? "";
        var trimmed = raw.Trim();

        // 1. İsim değişmediyse sessizce kapat
        if (trimmed == item.Name)
        {
            item.IsEditing = false;
            item.EditingName = item.Name;
            RestoreFocusToActiveItem(item);
            return;
        }

        // 2. Boş isim kontrolü (Windows Gezgini uyarısı)
        if (string.IsNullOrWhiteSpace(trimmed))
        {
            item.IsEditing = false;
            item.EditingName = item.Name;
            if (SyncStatusText != null)
            {
                SyncStatusText.Text = "Bir dosya adı yazmalısınız.";
            }
            RestoreFocusToActiveItem(item);
            return;
        }

        // 3. Windows sonundaki nokta ve boşlukları temizler
        var newName = trimmed.TrimEnd('.', ' ');
        if (string.IsNullOrEmpty(newName))
        {
            item.IsEditing = false;
            item.EditingName = item.Name;
            RestoreFocusToActiveItem(item);
            return;
        }

        // 4. Aynı konumda aynı isimde dosya var mı kontrolü
        var collision = _items.FirstOrDefault(it => it != item && string.Equals(it.Name, newName, StringComparison.CurrentCultureIgnoreCase));
        if (collision != null)
        {
            await ShowOperationErrorAsync("Dosya veya Klasör Zaten Var",
                $"Bu konumda zaten '{newName}' adında bir {(collision.IsDirectory ? "klasör" : "dosya")} var. Lütfen farklı bir ad seçin.");
            if (textBox != null)
            {
                FocusAndSelectRenameText(textBox, 0);
            }
            return;
        }

        item.IsEditing = false;

        var server = CloudreveManager.Instance.ActiveServer;
        if (server == null) return;

        var client = new WebDAVClient(server);
        var parent = _currentPath.TrimEnd('/');
        var destPath = string.IsNullOrEmpty(parent) ? "/" + newName : parent + "/" + newName;

        LoadingRing.IsActive = true;
        var success = await client.MoveAsync(item.Path, destPath);
        LoadingRing.IsActive = false;

        if (success)
        {
            item.Name = newName;
            item.EditingName = newName;
            item.Path = destPath;
            if (SyncStatusText != null)
            {
                SyncStatusText.Text = $"Yeniden adlandırıldı: {newName}";
            }
            await LoadDirectoryAsync(_currentPath);
        }
        else
        {
            item.EditingName = item.Name;
            if (SyncStatusText != null)
            {
                SyncStatusText.Text = $"Yeniden adlandırılamadı: '{newName}'";
            }
        }

        RestoreFocusToActiveItem(item);
    }

    private void RestoreFocusToActiveItem(FileItem? item)
    {
        if (item == null) return;
        DispatcherQueue.TryEnqueue(() =>
        {
            var container = GetActiveItemContainer();
            if (container != null)
            {
                if (container.ContainerFromItem(item) is Control ctrl)
                {
                    ctrl.Focus(FocusState.Programmatic);
                }
            }
        });
    }

    #endregion

    #region Sistem Panosu İşlemleri (Ctrl+C, Ctrl+X, Ctrl+V)

    private readonly List<FileItem> _clipboardItems = new();
    private readonly HashSet<string> _lastExportedClipboardPaths = new(StringComparer.OrdinalIgnoreCase);
    private bool _isClipboardCut = false;

    private void ContextCopy_Click(object sender, RoutedEventArgs e)
    {
        CopySelectedItemsToClipboard();
    }

    private void ContextCut_Click(object sender, RoutedEventArgs e)
    {
        CutSelectedItemsToClipboard();
    }

    private async void ContextPaste_Click(object sender, RoutedEventArgs e)
    {
        await PasteFromClipboardAsync();
    }

    private async void CopySelectedItemsToClipboard()
    {
        var selected = GetSelectedItems();
        if (selected.Count == 0) return;

        var server = CloudreveManager.Instance.ActiveServer;
        if (server == null) return;
        var client = new WebDAVClient(server);

        foreach (var it in _items) it.IsCut = false;
        _clipboardItems.Clear();
        _clipboardItems.AddRange(selected);
        _isClipboardCut = false;

        LoadingRing.IsActive = true;
        if (SyncStatusText != null)
        {
            SyncStatusText.Text = $"{selected.Count} öğe panoya hazırlanıyor...";
        }

        try
        {
            var localPaths = await FileExportService.PrepareAsync(client, selected);

            if (localPaths.Count > 0)
            {
                await WindowsClipboardHelper.SetClipboardFilesAsync(localPaths, isCut: false);
                _lastExportedClipboardPaths.Clear();
                foreach (var p in localPaths) _lastExportedClipboardPaths.Add(Path.GetFullPath(p));
            }

            if (SyncStatusText != null)
            {
                SyncStatusText.Text = $"{selected.Count} öğe panoya kopyalandı (Masaüstü veya klasörlere yapıştırabilirsiniz)";
            }
        }
        catch (Exception ex)
        {
            if (SyncStatusText != null) SyncStatusText.Text = $"Kopyalama hatası: {ex.Message}";
        }
        finally
        {
            LoadingRing.IsActive = false;
        }
    }

    private async void CutSelectedItemsToClipboard()
    {
        var selected = GetSelectedItems();
        if (selected.Count == 0) return;

        var server = CloudreveManager.Instance.ActiveServer;
        if (server == null) return;
        var client = new WebDAVClient(server);

        foreach (var it in _items) it.IsCut = false;
        _clipboardItems.Clear();
        _clipboardItems.AddRange(selected);
        _isClipboardCut = true;

        foreach (var it in selected)
        {
            it.IsCut = true;
        }

        LoadingRing.IsActive = true;
        if (SyncStatusText != null)
        {
            SyncStatusText.Text = $"{selected.Count} öğe kesiliyor...";
        }

        try
        {
            var localPaths = await FileExportService.PrepareAsync(client, selected);

            if (localPaths.Count > 0)
            {
                await WindowsClipboardHelper.SetClipboardFilesAsync(localPaths, isCut: true);
                _lastExportedClipboardPaths.Clear();
                foreach (var p in localPaths) _lastExportedClipboardPaths.Add(Path.GetFullPath(p));
            }

            if (SyncStatusText != null)
            {
                SyncStatusText.Text = $"{selected.Count} öğe kesildi (Masaüstü veya klasörlere yapıştırabilirsiniz)";
            }
        }
        catch (Exception ex)
        {
            if (SyncStatusText != null) SyncStatusText.Text = $"Kesme hatası: {ex.Message}";
        }
        finally
        {
            LoadingRing.IsActive = false;
        }
    }

    private async Task PasteFromClipboardAsync()
    {
        var server = CloudreveManager.Instance.ActiveServer;
        if (server == null) return;
        var client = new WebDAVClient(server);

        // 1. Windows Sistem Panosundan dışarıdan kopyalanan dosyaları kontrol et (HDrive'ın kendi dışa aktardığı kopyalar hariç)
        try
        {
            var clipData = Clipboard.GetContent();
            if (clipData.Contains(StandardDataFormats.StorageItems))
            {
                var storageItems = await clipData.GetStorageItemsAsync();
                if (storageItems != null && storageItems.Count > 0)
                {
                    bool isInternalExport = _clipboardItems.Count > 0 &&
                        _lastExportedClipboardPaths.Count > 0 &&
                        storageItems.All(it => !string.IsNullOrEmpty(it.Path) && _lastExportedClipboardPaths.Contains(Path.GetFullPath(it.Path)));

                    if (!isInternalExport)
                    {
                        LoadingRing.IsActive = true;
                        int successCount = 0;
                        foreach (var it in storageItems)
                        {
                            if (it is Windows.Storage.StorageFile file)
                            {
                                var ok = await client.UploadFileAsync(file.Path, _currentPath);
                                if (ok) successCount++;
                            }
                            else if (it is Windows.Storage.StorageFolder folder)
                            {
                                var ok = await client.UploadFolderRecursiveAsync(folder.Path, _currentPath);
                                if (ok) successCount++;
                            }
                        }
                        LoadingRing.IsActive = false;
                        if (SyncStatusText != null)
                        {
                            SyncStatusText.Text = $"{successCount} öğe panodan yüklendi";
                        }
                        await LoadDirectoryAsync(_currentPath);
                        return;
                    }
                }
            }
            else if (clipData.Contains(StandardDataFormats.Text))
            {
                var text = await clipData.GetTextAsync();
                if (!string.IsNullOrWhiteSpace(text))
                {
                    var lines = text.Split(new[] { '\r', '\n' }, StringSplitOptions.RemoveEmptyEntries);
                    var validPaths = lines.Where(l => File.Exists(l) || Directory.Exists(l)).ToList();
                    bool isInternalExport = _clipboardItems.Count > 0 &&
                        _lastExportedClipboardPaths.Count > 0 &&
                        validPaths.Count > 0 &&
                        validPaths.All(p => _lastExportedClipboardPaths.Contains(Path.GetFullPath(p)));

                    if (validPaths.Count > 0 && !isInternalExport)
                    {
                        LoadingRing.IsActive = true;
                        int successCount = 0;
                        foreach (var path in validPaths)
                        {
                            if (File.Exists(path))
                            {
                                var ok = await client.UploadFileAsync(path, _currentPath);
                                if (ok) successCount++;
                            }
                            else if (Directory.Exists(path))
                            {
                                var ok = await client.UploadFolderRecursiveAsync(path, _currentPath);
                                if (ok) successCount++;
                            }
                        }
                        LoadingRing.IsActive = false;
                        if (SyncStatusText != null)
                        {
                            SyncStatusText.Text = $"{successCount} öğe panodan yüklendi";
                        }
                        await LoadDirectoryAsync(_currentPath);
                        return;
                    }
                }
            }
        }
        catch { }

        // 2. HDrive içi kesme / kopyalama yapıştırma işlemi
        if (_clipboardItems.Count > 0)
        {
            LoadingRing.IsActive = true;
            var parent = _currentPath.TrimEnd('/');

            foreach (var item in _clipboardItems)
            {
                var destPath = string.IsNullOrEmpty(parent) ? "/" + item.Name : parent + "/" + item.Name;
                if (item.Path.Equals(destPath, StringComparison.OrdinalIgnoreCase)) continue;

                if (_isClipboardCut)
                {
                    try
                    {
                        await client.MoveAsync(item.Path, destPath);
                    }
                    catch
                    {
                        if (item.IsDirectory)
                        {
                            var localDir = await client.DownloadFolderToCacheAsync(item.Path, item.Name);
                            if (!string.IsNullOrEmpty(localDir) && Directory.Exists(localDir))
                            {
                                await client.UploadFolderRecursiveAsync(localDir, _currentPath);
                                await client.DeleteAsync(item.Path);
                            }
                        }
                        else
                        {
                            var local = await client.DownloadFileToCacheAsync(item.Path, item.Name, item.ContentType);
                            if (!string.IsNullOrEmpty(local) && File.Exists(local))
                            {
                                await client.UploadFileAsync(local, _currentPath);
                                await client.DeleteAsync(item.Path);
                            }
                        }
                    }
                }
                else if (item.IsDirectory)
                {
                    var localDir = await client.DownloadFolderToCacheAsync(item.Path, item.Name);
                    if (!string.IsNullOrEmpty(localDir) && Directory.Exists(localDir))
                    {
                        await client.UploadFolderRecursiveAsync(localDir, _currentPath);
                    }
                }
                else
                {
                    var local = await client.DownloadFileToCacheAsync(item.Path, item.Name, item.ContentType);
                    if (!string.IsNullOrEmpty(local) && File.Exists(local))
                    {
                        await client.UploadFileAsync(local, _currentPath);
                    }
                }
            }

            foreach (var it in _items) it.IsCut = false;
            if (_isClipboardCut)
            {
                _clipboardItems.Clear();
                _lastExportedClipboardPaths.Clear();
                _isClipboardCut = false;
            }
            LoadingRing.IsActive = false;

            await LoadDirectoryAsync(_currentPath);
        }
    }

    #endregion

    #region Dosya Özellikleri (Alt+Enter / Properties)

    private async void ContextProperties_Click(object sender, RoutedEventArgs e)
    {
        var item = GetSelectedItems().FirstOrDefault() ?? _selectedItem;
        if (item != null)
        {
            await ShowPropertiesAsync(item);
        }
    }

    private async Task ShowPropertiesAsync(FileItem? item)
    {
        if (item == null) return;

        try
        {
            var dialog = new FilePropertiesDialog(item)
            {
                XamlRoot = this.Content.XamlRoot
            };
            await dialog.ShowAsync();
        }
        catch (Exception ex)
        {
            Debug.WriteLine($"ShowProperties error: {ex.Message}");
        }
    }

    #endregion

    #region Fare ile Çerçeve Çizerek Çoklu Seçim (Marquee / Rubber-Band Selection)

    private bool _isMarqueeSelecting = false;
    private Windows.Foundation.Point _marqueeStartPoint;
    private readonly HashSet<FileItem> _marqueeInitialSelection = new();

    private static bool IsItemOrChildOfItem(DependencyObject? obj)
    {
        while (obj != null && obj is not ListViewBase)
        {
            if (obj is GridViewItem or ListViewItem) return true;
            if (obj is FrameworkElement fe && fe.DataContext is FileItem) return true;
            obj = VisualTreeHelper.GetParent(obj);
        }
        return false;
    }

    private void FileArea_PointerPressed(object sender, PointerRoutedEventArgs e)
    {
        var point = e.GetCurrentPoint(FileAreaGrid);
        if (point.Properties.IsLeftButtonPressed)
        {
            if (e.OriginalSource is DependencyObject dep && IsItemOrChildOfItem(dep))
            {
                return;
            }

            if (!string.IsNullOrEmpty(SearchBox.Text))
            {
                SearchBox.Text = "";
                ApplySearchFilter("");
            }

            _isMarqueeSelecting = true;
            _marqueeStartPoint = point.Position;

            Canvas.SetLeft(SelectionBox, _marqueeStartPoint.X);
            Canvas.SetTop(SelectionBox, _marqueeStartPoint.Y);
            SelectionBox.Width = 0;
            SelectionBox.Height = 0;
            SelectionBox.Visibility = Visibility.Visible;

            FileAreaGrid.CapturePointer(e.Pointer);

            var isCtrl = Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(Windows.System.VirtualKey.Control)
                .HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);
            var isShift = Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(Windows.System.VirtualKey.Shift)
                .HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);

            _marqueeInitialSelection.Clear();
            var container = GetActiveItemContainer();
            if (isCtrl || isShift)
            {
                if (container != null)
                {
                    foreach (var it in container.SelectedItems.OfType<FileItem>())
                    {
                        _marqueeInitialSelection.Add(it);
                    }
                }
            }
            else
            {
                ClearSelection();
            }

            e.Handled = true;
        }
    }

    private void FileArea_PointerMoved(object sender, PointerRoutedEventArgs e)
    {
        if (!_isMarqueeSelecting) return;

        var currentPoint = e.GetCurrentPoint(FileAreaGrid).Position;

        var left = Math.Min(_marqueeStartPoint.X, currentPoint.X);
        var top = Math.Min(_marqueeStartPoint.Y, currentPoint.Y);
        var width = Math.Abs(currentPoint.X - _marqueeStartPoint.X);
        var height = Math.Abs(currentPoint.Y - _marqueeStartPoint.Y);

        Canvas.SetLeft(SelectionBox, left);
        Canvas.SetTop(SelectionBox, top);
        SelectionBox.Width = width;
        SelectionBox.Height = height;

        if (width > 4 && height > 4)
        {
            UpdateMarqueeSelection(new Windows.Foundation.Rect(left, top, width, height));
        }

        e.Handled = true;
    }

    private void FileArea_PointerReleased(object sender, PointerRoutedEventArgs e)
    {
        if (_isMarqueeSelecting)
        {
            _isMarqueeSelecting = false;
            _marqueeInitialSelection.Clear();
            SelectionBox.Visibility = Visibility.Collapsed;
            try
            {
                FileAreaGrid.ReleasePointerCapture(e.Pointer);
            }
            catch { }
            e.Handled = true;
        }
    }

    private void UpdateMarqueeSelection(Windows.Foundation.Rect marqueeRect)
    {
        var container = GetActiveItemContainer();
        if (container == null) return;

        var isCtrl = Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(Windows.System.VirtualKey.Control)
            .HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);
        var isShift = Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(Windows.System.VirtualKey.Shift)
            .HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);

        for (int i = 0; i < container.Items.Count; i++)
        {
            if (container.ContainerFromIndex(i) is FrameworkElement itemElement && itemElement.DataContext is FileItem item)
            {
                var transform = itemElement.TransformToVisual(FileAreaGrid);
                var bounds = transform.TransformBounds(new Windows.Foundation.Rect(0, 0, itemElement.ActualWidth, itemElement.ActualHeight));

                bool intersects = RectIntersects(marqueeRect, bounds);
                if (isCtrl || isShift)
                {
                    bool shouldBeSelected = _marqueeInitialSelection.Contains(item) ^ intersects;
                    if (shouldBeSelected && !container.SelectedItems.Contains(item))
                    {
                        container.SelectedItems.Add(item);
                    }
                    else if (!shouldBeSelected && container.SelectedItems.Contains(item))
                    {
                        container.SelectedItems.Remove(item);
                    }
                }
                else
                {
                    if (intersects && !container.SelectedItems.Contains(item))
                    {
                        container.SelectedItems.Add(item);
                    }
                    else if (!intersects && container.SelectedItems.Contains(item))
                    {
                        container.SelectedItems.Remove(item);
                    }
                }
            }
        }
        UpdateItemCountStatus();
    }

    private static bool RectIntersects(Windows.Foundation.Rect r1, Windows.Foundation.Rect r2)
    {
        return !(r2.Left > r1.Right || r2.Right < r1.Left || r2.Top > r1.Bottom || r2.Bottom < r1.Top);
    }

    #endregion

    private async void ContextDelete_Click(object sender, RoutedEventArgs e)
    {
        var itemsToDelete = GetSelectedItems();
        if (itemsToDelete.Count == 0) return;

        var prompt = itemsToDelete.Count == 1
            ? $"'{itemsToDelete[0].Name}' öğesini kalıcı olarak silmek istediğinizden emin misiniz?"
            : $"Seçili {itemsToDelete.Count} öğeyi kalıcı olarak silmek istediğinizden emin misiniz?";

        if (CloudreveManager.Instance.ActiveServer?.Protocol == StorageProtocol.GoogleDrive)
            prompt = $"Seçili {itemsToDelete.Count} öğe Google Drive çöp kutusuna taşınsın mı?";
        var confirmDialog = new ContentDialog
        {
            Title = "Silinsin mi?",
            Content = prompt,
            PrimaryButtonText = "Sil",
            CloseButtonText = "İptal",
            DefaultButton = ContentDialogButton.Close,
            XamlRoot = this.Content.XamlRoot
        };

        var result = await confirmDialog.ShowAsync();
        if (result == ContentDialogResult.Primary)
        {
            LoadingRing.IsActive = true;
            var server = CloudreveManager.Instance.ActiveServer;
            if (server == null) { LoadingRing.IsActive = false; return; }
            var errors = new List<string>();
            try
            {
                var client = new WebDAVClient(server);
                foreach (var item in itemsToDelete)
                {
                    try { if (!await client.MoveToTrashAsync(item.Path, item.IsDirectory)) errors.Add(item.Name); }
                    catch (Exception error) { errors.Add(item.Name + ": " + error.Message); }
                }
                _selectedItem = null;
                UpdatePreviewPane(null);
                await LoadDirectoryAsync(_currentPath);
            }
            finally { LoadingRing.IsActive = false; }
            if (errors.Count > 0) await ShowOperationErrorAsync("Bazı öğeler silinemedi", string.Join("\n", errors));
        }
    }

    #region Sürükle ve Bırak (Drag & Drop) Desteği

    /// <summary>
    /// HDrive içinden Windows Masaüstüne, Explorer'a veya başka programlara dosya sürükleyip kopyalama (Çoklu Seçim Destekli Yerel Sürükleme)
    /// </summary>
    private void FileList_DragItemsStarting(object sender, DragItemsStartingEventArgs e)
    {
        var selectedItems = e.Items?.OfType<FileItem>().ToList() ?? GetSelectedItems();
        var config = CloudreveManager.Instance.ActiveServer;
        if (selectedItems.Count == 0 || config == null)
        {
            e.Cancel = true;
            return;
        }

        if (selectedItems.Count == 1 && selectedItems[0].IsDirectory)
        {
            e.Data.Properties["HDrive_Folder_Name"] = selectedItems[0].Name;
            e.Data.Properties["HDrive_Folder_Path"] = selectedItems[0].Path;
        }

        var internalPaths = selectedItems.Select(item => item.Path).ToList();
        e.Data.Properties["HDrive_Internal_Items"] = internalPaths;

        // Snapshot the selection and account before the user changes tabs/accounts.
        var selection = selectedItems.Select(item => new FileItem
        {
            Name = item.Name, Path = item.Path, IsDirectory = item.IsDirectory
        }).ToList();
        var client = new WebDAVClient(config);
        e.Data.RequestedOperation = DataPackageOperation.Copy | DataPackageOperation.Move;
        foreach (var extension in selection.Where(item => !item.IsDirectory)
                     .Select(item => Path.GetExtension(item.Name)).Where(ext => !string.IsNullOrEmpty(ext)).Distinct())
            e.Data.Properties.FileTypes.Add(extension);

        // DragItemsStarting has no deferral. Advertise files immediately and materialize
        // them when the target requests StorageItems, including on a cold cache.
        var prepared = new Lazy<Task<List<IStorageItem>>>(() => PrepareDraggedItemsAsync(client, selection));
        _ = prepared.Value;
        e.Data.SetDataProvider(StandardDataFormats.StorageItems, async request =>
        {
            var deferral = request.GetDeferral();
            try
            {
                DispatcherQueue.TryEnqueue(() =>
                    SyncStatusText.Text = $"{selection.Count} öğe sürüklemek için hazırlanıyor...");
                request.SetData(await prepared.Value);
                DispatcherQueue.TryEnqueue(() =>
                    SyncStatusText.Text = $"{selection.Count} öğe kopyalanmaya hazır");
            }
            catch (Exception ex)
            {
                Debug.WriteLine($"Drag export failed: {ex}");
                DispatcherQueue.TryEnqueue(() =>
                    SyncStatusText.Text = $"Dosyalar sürüklenemedi: {ex.Message}");
            }
            finally
            {
                deferral.Complete();
            }
        });
    }

    private static async Task<List<IStorageItem>> PrepareDraggedItemsAsync(WebDAVClient client, List<FileItem> selection)
    {
        var storageItems = new List<IStorageItem>();
        foreach (var localPath in await FileExportService.PrepareAsync(client, selection))
        {
            if (Directory.Exists(localPath))
                storageItems.Add(await StorageFolder.GetFolderFromPathAsync(localPath));
            else
                storageItems.Add(await StorageFile.GetFileFromPathAsync(localPath));
        }
        return storageItems;
    }

    private static FileItem? FindFileItemFromVisual(DependencyObject? obj)
    {
        while (obj != null)
        {
            if (obj is FrameworkElement fe && fe.DataContext is FileItem item)
            {
                return item;
            }
            obj = VisualTreeHelper.GetParent(obj);
        }
        return null;
    }

    /// <summary>
    /// Dışarıdan veya içeriden HDrive içine dosya sürüklendiğinde görsel geribildirim sağlama
    /// </summary>
    private void FileArea_DragOver(object sender, DragEventArgs e)
    {
        var targetFolder = FindFileItemFromVisual(e.OriginalSource as DependencyObject);

        // İç taşıma kontrolü (HDrive içindeki dosyaları klasöre sürükleme)
        if (e.DataView.Properties.TryGetValue("HDrive_Internal_Items", out var itemsObj) &&
            itemsObj is List<string> sourcePaths && sourcePaths.Count > 0)
        {
            if (targetFolder != null && targetFolder.IsDirectory)
            {
                // Döngü kontrolü: Kendisine veya alt klasörlerine taşınamaz
                bool isCycle = sourcePaths.Any(p =>
                {
                    var cleanSrc = p.TrimEnd('/');
                    var cleanTarget = targetFolder.Path.TrimEnd('/');
                    return cleanSrc.Equals(cleanTarget, StringComparison.OrdinalIgnoreCase) ||
                           cleanTarget.StartsWith(cleanSrc + "/", StringComparison.OrdinalIgnoreCase);
                });

                if (isCycle)
                {
                    e.AcceptedOperation = DataPackageOperation.None;
                    e.DragUIOverride.Caption = "Kendi içine taşınamaz";
                    e.DragUIOverride.IsCaptionVisible = true;
                    e.DragUIOverride.IsGlyphVisible = true;
                }
                else
                {
                    e.AcceptedOperation = DataPackageOperation.Move;
                    e.DragUIOverride.Caption = $"\"{targetFolder.Name}\" klasörüne taşı ({sourcePaths.Count} öğe)";
                    e.DragUIOverride.IsCaptionVisible = true;
                    e.DragUIOverride.IsContentVisible = true;
                    e.DragUIOverride.IsGlyphVisible = true;
                }
            }
            else
            {
                e.AcceptedOperation = DataPackageOperation.None;
            }
            return;
        }

        // Dışarıdan (Windows Explorer, Masaüstü) HDrive içine dosya/klasör sürükleme
        if (e.DataView.Contains(StandardDataFormats.StorageItems))
        {
            e.AcceptedOperation = DataPackageOperation.Copy;
            if (targetFolder != null && targetFolder.IsDirectory)
            {
                e.DragUIOverride.Caption = $"\"{targetFolder.Name}\" klasörüne yükle";
            }
            else
            {
                e.DragUIOverride.Caption = "HDrive'a Kopyala / Yükle";
            }
            e.DragUIOverride.IsCaptionVisible = true;
            e.DragUIOverride.IsContentVisible = true;
            e.DragUIOverride.IsGlyphVisible = true;
        }
    }

    /// <summary>
    /// Windows Explorer veya Masaüstünden HDrive içine bırakılan dosyaları otomatik Cloudreve'e yükleme veya iç klasöre taşıma
    /// </summary>
    private async void FileArea_Drop(object sender, DragEventArgs e)
    {
        // 1. İç taşıma (HDrive içi klasöre bırakma)
        if (e.DataView.Properties.TryGetValue("HDrive_Internal_Items", out var itemsObj) &&
            itemsObj is List<string> sourcePaths && sourcePaths.Count > 0)
        {
            var targetFolder = FindFileItemFromVisual(e.OriginalSource as DependencyObject);
            if (targetFolder != null && targetFolder.IsDirectory)
            {
                // Döngü kontrolü
                if (sourcePaths.Any(p =>
                {
                    var cleanSrc = p.TrimEnd('/');
                    var cleanTarget = targetFolder.Path.TrimEnd('/');
                    return cleanSrc.Equals(cleanTarget, StringComparison.OrdinalIgnoreCase) ||
                           cleanTarget.StartsWith(cleanSrc + "/", StringComparison.OrdinalIgnoreCase);
                }))
                {
                    return;
                }

                var deferral = e.GetDeferral();
                try
                {
                    var srv = CloudreveManager.Instance.ActiveServer;
                    if (srv == null) return;
                    var client = new WebDAVClient(srv);
                    LoadingRing.IsActive = true;
                    int movedCount = 0;
                    string destDir = targetFolder.Path.TrimEnd('/');

                    foreach (var src in sourcePaths)
                    {
                        var itemName = Path.GetFileName(src.TrimEnd('/'));
                        var destPath = $"{destDir}/{itemName}";
                        if (!src.TrimEnd('/').Equals(destPath.TrimEnd('/'), StringComparison.OrdinalIgnoreCase))
                        {
                            DispatcherQueue.TryEnqueue(() =>
                                SyncStatusText.Text = $"{itemName} taşınıyor...");
                            var ok = await client.MoveAsync(src, destPath);
                            if (ok) movedCount++;
                        }
                    }

                    DispatcherQueue.TryEnqueue(() =>
                        SyncStatusText.Text = movedCount > 0 ? $"{movedCount} öğe \"{targetFolder.Name}\" klasörüne taşındı" : "Taşıma tamamlandı");
                    await LoadDirectoryAsync(_currentPath);
                }
                catch (Exception ex)
                {
                    Debug.WriteLine($"Drop move error: {ex.Message}");
                    DispatcherQueue.TryEnqueue(() =>
                        SyncStatusText.Text = $"Taşıma hatası: {ex.Message}");
                }
                finally
                {
                    LoadingRing.IsActive = false;
                    deferral.Complete();
                }
                return;
            }
        }

        // 2. Dışarıdan dosya/klasör bırakma (Explorer, Masaüstü)
        if (e.DataView.Contains(StandardDataFormats.StorageItems))
        {
            var deferral = e.GetDeferral();
            try
            {
                var targetFolder = FindFileItemFromVisual(e.OriginalSource as DependencyObject);
                var targetDir = (targetFolder != null && targetFolder.IsDirectory)
                    ? targetFolder.Path
                    : _currentPath;

                var items = await e.DataView.GetStorageItemsAsync();
                if (items.Count > 0)
                {
                    LoadingRing.IsActive = true;
                    var srv = CloudreveManager.Instance.ActiveServer;
                    if (srv == null) return;
                    var client = new WebDAVClient(srv);
                    int uploadedCount = 0;

                    for (int i = 0; i < items.Count; i++)
                    {
                        var item = items[i];
                        DispatcherQueue.TryEnqueue(() =>
                            SyncStatusText.Text = $"Yükleniyor ({i + 1}/{items.Count}): {item.Name}...");
                        uploadedCount += await UploadStorageItemRecursivelyAsync(item, targetDir, client);
                    }

                    LoadingRing.IsActive = false;
                    var targetName = (targetFolder != null && targetFolder.IsDirectory) ? $" \"{targetFolder.Name}\" içine" : "";
                    DispatcherQueue.TryEnqueue(() =>
                        SyncStatusText.Text = $"{uploadedCount} öğe{targetName} başarıyla yüklendi");

                    if (uploadedCount > 0)
                    {
                        await LoadDirectoryAsync(_currentPath);
                    }
                }
            }
            catch (Exception ex)
            {
                Debug.WriteLine($"Drop error: {ex.Message}");
                DispatcherQueue.TryEnqueue(() =>
                    SyncStatusText.Text = $"Yükleme hatası: {ex.Message}");
            }
            finally
            {
                LoadingRing.IsActive = false;
                deferral.Complete();
            }
        }
    }

    private async Task<int> UploadStorageItemRecursivelyAsync(IStorageItem item, string remoteDir, WebDAVClient client)
    {
        int count = 0;
        if (item is StorageFile file)
        {
            DispatcherQueue.TryEnqueue(() =>
                SyncStatusText.Text = $"Yükleniyor: {file.Name}...");
            var ok = await client.UploadFileAsync(file.Path, remoteDir);
            if (ok)
            {
                count++;
            }
        }
        else if (item is StorageFolder folder)
        {
            var targetSubDir = remoteDir.TrimEnd('/') + "/" + folder.Name;
            DispatcherQueue.TryEnqueue(() =>
                SyncStatusText.Text = $"Klasör oluşturuluyor: {folder.Name}...");
            await client.CreateFolderAsync(targetSubDir);

            var subItems = await folder.GetItemsAsync();
            foreach (var sub in subItems)
            {
                count += await UploadStorageItemRecursivelyAsync(sub, targetSubDir, client);
            }
        }
        return count;
    }

    #endregion

    #region Üç Nokta (...) Menüsü ve Hızlı Eylemler



    private void SelectAll_Click(object sender, RoutedEventArgs e)
    {
        var container = GetActiveItemContainer();
        container?.SelectAll();
        UpdateItemCountStatus();
    }

    private async void OpenSettings_Click(object sender, RoutedEventArgs e)
    {
        await OpenSettingsDialogAsync();
    }

    private void TransferButton_Click(object sender, RoutedEventArgs e)
    {
        if (TransferManager.Instance.PersistenceError is string error) StatusConnectionText.Text = error;
        TransferEmptyState.Visibility = TransferManager.Instance.Items.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    private void TransferClearCompleted_Click(object sender, RoutedEventArgs e)
    {
        TransferManager.Instance.ClearCompleted();
        TransferEmptyState.Visibility = TransferManager.Instance.Items.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    private void TransferCancel_Click(object sender, RoutedEventArgs e)
    {
        if (sender is FrameworkElement fe && fe.Tag is Guid id)
        {
            TransferManager.Instance.CancelTask(id);
        }
    }

    private void TransferRetry_Click(object sender, RoutedEventArgs e)
    {
        if (sender is FrameworkElement fe && fe.Tag is Guid id)
        {
            TransferManager.Instance.RetryTask(id);
        }
    }

    #region Kenar Çubuğu Sabit Klasörler (Pinned Favorites)

    private List<PinnedFolder> _pinnedFolders = new();

    private string GetPinnedFoldersFilePath()
    {
        var dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "HDrive");
        Directory.CreateDirectory(dir);
        var server = CloudreveManager.Instance.ActiveServer;
        var serverKey = !string.IsNullOrEmpty(server?.Username) ? server.Username.Replace("@", "_").Replace(".", "_") : "global";
        return Path.Combine(dir, $"pinned_folders_{serverKey}.json");
    }

    private void LoadPinnedFolders()
    {
        try
        {
            var filePath = GetPinnedFoldersFilePath();
            if (File.Exists(filePath))
            {
                var json = File.ReadAllText(filePath);
                _pinnedFolders = System.Text.Json.JsonSerializer.Deserialize<List<PinnedFolder>>(json) ?? new();
            }
            else
            {
                _pinnedFolders = new();
            }
        }
        catch
        {
            _pinnedFolders = new();
        }
        UpdateSidebar();
    }

    private void SavePinnedFolders()
    {
        try
        {
            var filePath = GetPinnedFoldersFilePath();
            var json = System.Text.Json.JsonSerializer.Serialize(_pinnedFolders, new System.Text.Json.JsonSerializerOptions { WriteIndented = true });
            File.WriteAllText(filePath, json);
        }
        catch (Exception ex)
        {
            Debug.WriteLine($"Failed to save pinned folders: {ex.Message}");
        }
    }

    private string _currentSidebarTag = "cloud";

    private void UpdateSidebar()
    {
        // 1. TÜM DOSYALAR (Aktif Sürücü Kökü)
        var activeServer = CloudreveManager.Instance.ActiveServer;
        if (AllFilesNavItem != null)
        {
            AllFilesNavItem.Content = activeServer != null ? activeServer.Name : "Tüm Dosyalar";
            AllFilesNavItem.Icon = new FontIcon 
            { 
                Glyph = activeServer?.GlyphIcon ?? "\uE753",
                Foreground = new SolidColorBrush(Windows.UI.Color.FromArgb(255, 0, 120, 212))
            };
        }

        // 2. Dinamik olarak eklenen öğeleri temizle (AllFilesNavItem hariç)
        var itemsToRemove = NavView.MenuItems
            .Where(x => !ReferenceEquals(x, AllFilesNavItem))
            .ToList();

        foreach (var item in itemsToRemove)
        {
            NavView.MenuItems.Remove(item);
        }

        // 3. HIZLI ERİŞİM (Son Kullanılanlar)
        var recentsNavItem = new NavigationViewItem
        {
            Content = "Son Kullanılanlar",
            Tag = "recents",
            Icon = new FontIcon 
            { 
                Glyph = "\uE823", 
                Foreground = new SolidColorBrush(Windows.UI.Color.FromArgb(255, 0, 120, 212)) 
            }
        };
        var recentsFlyout = new MenuFlyout();
        var clearRecentsItem = new MenuFlyoutItem
        {
            Text = "Son Kullanılanları Temizle",
            Icon = new FontIcon { Glyph = "\uE74D" }
        };
        clearRecentsItem.Click += (s, e) =>
        {
            OrganizationService.Instance.ClearRecents(CloudreveManager.Instance.ActiveServer);
            if (_currentSidebarTag == "recents")
            {
                LoadRecentsView();
            }
        };
        recentsFlyout.Items.Add(clearRecentsItem);
        recentsNavItem.ContextFlyout = recentsFlyout;
        NavView.MenuItems.Add(recentsNavItem);

        // 4. FAVORİLER (Sabit Klasör ve Dosyalar)
        if (_pinnedFolders.Count > 0)
        {
            NavView.MenuItems.Add(new NavigationViewItemHeader { Content = "Favoriler" });

            foreach (var pinned in _pinnedFolders)
            {
                var navItem = new NavigationViewItem
                {
                    Content = pinned.Name,
                    Tag = $"pinned:{pinned.Path}",
                    Icon = new FontIcon 
                    { 
                        Glyph = pinned.IsDirectory ? "\uE8B7" : "\uE7C3", 
                        Foreground = new SolidColorBrush(Windows.UI.Color.FromArgb(255, 234, 163, 0)) 
                    }
                };

                var flyout = new MenuFlyout();
                var unpinItem = new MenuFlyoutItem
                {
                    Text = "Kenar Çubuğundan Kaldır",
                    Icon = new FontIcon { Glyph = "\uE77A" }
                };
                var pinnedPath = pinned.Path;
                unpinItem.Click += (s, e) => UnpinFolder(pinnedPath);
                flyout.Items.Add(unpinItem);
                navItem.ContextFlyout = flyout;

                NavView.MenuItems.Add(navItem);
            }
        }

        // 5. ETİKETLER (Açılır-Kapanır Renk Filtreleri)
        var allTags = OrganizationService.Instance.GetAllTags(CloudreveManager.Instance.ActiveServer);
        var tagsGroupItem = new NavigationViewItem
        {
            Content = "Etiketler",
            Icon = new FontIcon { Glyph = "\uE8EC" },
            SelectsOnInvoked = false,
            IsExpanded = _currentSidebarTag.StartsWith("tag:")
        };
        if (allTags.Count > 0)
        {
            tagsGroupItem.InfoBadge = new InfoBadge { Value = allTags.Count };
        }
        foreach (var tagDef in TagColorDefinition.All)
        {
            var hex = tagDef.Hex;
            var tagCount = allTags.Values.Count(v => v.Equals(hex, StringComparison.OrdinalIgnoreCase));
            var tagItem = new NavigationViewItem
            {
                Content = tagDef.Name,
                Tag = $"tag:{hex}",
                Icon = new FontIcon
                {
                    Glyph = "\uE8EC",
                    Foreground = new SolidColorBrush(ParseColorHex(hex))
                }
            };
            if (tagCount > 0)
            {
                tagItem.InfoBadge = new InfoBadge { Value = tagCount };
            }
            tagsGroupItem.MenuItems.Add(tagItem);
        }
        NavView.MenuItems.Add(tagsGroupItem);
    }

    private void PinFolder(string name, string path, bool isDirectory = true)
    {
        var cleanPath = path.Trim('/');
        if (string.IsNullOrEmpty(cleanPath)) return;

        if (!_pinnedFolders.Any(p => p.Path.Equals(cleanPath, StringComparison.OrdinalIgnoreCase)))
        {
            _pinnedFolders.Add(new PinnedFolder(name, cleanPath, isDirectory));
            SavePinnedFolders();
            UpdateSidebar();
        }
    }

    private void UnpinFolder(string path)
    {
        var cleanPath = path.Trim('/');
        _pinnedFolders.RemoveAll(p => p.Path.Equals(cleanPath, StringComparison.OrdinalIgnoreCase));
        SavePinnedFolders();
        UpdateSidebar();
    }

    private bool IsFolderPinned(string path)
    {
        var cleanPath = path.Trim('/');
        return _pinnedFolders.Any(p => p.Path.Equals(cleanPath, StringComparison.OrdinalIgnoreCase));
    }

    private void ContextPin_Click(object sender, RoutedEventArgs e)
    {
        if (_selectedItem != null)
        {
            if (IsFolderPinned(_selectedItem.Path))
            {
                UnpinFolder(_selectedItem.Path);
            }
            else
            {
                PinFolder(_selectedItem.Name, _selectedItem.Path, _selectedItem.IsDirectory);
            }
        }
    }

    private void ContextTag_Click(object sender, RoutedEventArgs e)
    {
        if (sender is MenuFlyoutItem menuItem && menuItem.Tag is string colorHex)
        {
            var targets = GetSelectedItems();
            if (targets.Count == 0 && _selectedItem != null) targets.Add(_selectedItem);
            var server = CloudreveManager.Instance.ActiveServer;
            foreach (var item in targets)
            {
                OrganizationService.Instance.SetTag(server, item.Path, colorHex);
                item.TagColor = colorHex;
            }
            UpdateSidebar();
        }
    }

    private void ContextClearTag_Click(object sender, RoutedEventArgs e)
    {
        var targets = GetSelectedItems();
        if (targets.Count == 0 && _selectedItem != null) targets.Add(_selectedItem);
        var server = CloudreveManager.Instance.ActiveServer;
        foreach (var item in targets)
        {
            OrganizationService.Instance.RemoveTag(server, item.Path);
            item.TagColor = null;
        }
        UpdateSidebar();
    }

    private void ContextFolderColor_Click(object sender, RoutedEventArgs e)
    {
        if (sender is MenuFlyoutItem menuItem && menuItem.Tag is string colorHex)
        {
            var targets = GetSelectedItems();
            if (targets.Count == 0 && _selectedItem != null) targets.Add(_selectedItem);
            var server = CloudreveManager.Instance.ActiveServer;
            foreach (var item in targets.Where(i => i.IsDirectory))
            {
                OrganizationService.Instance.SetFolderColor(server, item.Path, colorHex);
                item.FolderColor = colorHex;
            }
        }
    }

    private void ContextClearFolderColor_Click(object sender, RoutedEventArgs e)
    {
        var targets = GetSelectedItems();
        if (targets.Count == 0 && _selectedItem != null) targets.Add(_selectedItem);
        var server = CloudreveManager.Instance.ActiveServer;
        foreach (var item in targets.Where(i => i.IsDirectory))
        {
            OrganizationService.Instance.RemoveFolderColor(server, item.Path);
            item.FolderColor = null;
        }
    }

    private void LoadRecentsView()
    {
        var recents = OrganizationService.Instance.GetRecents(CloudreveManager.Instance.ActiveServer);
        var tags = OrganizationService.Instance.GetAllTags(CloudreveManager.Instance.ActiveServer);
        var folderColors = OrganizationService.Instance.GetAllFolderColors(CloudreveManager.Instance.ActiveServer);

        _allItems.Clear();
        _items.Clear();

        foreach (var r in recents)
        {
            var clean = r.Path.Trim('/');
            var item = new FileItem
            {
                Name = r.Name,
                Path = r.Path,
                IsDirectory = r.IsDirectory,
                Size = r.Size,
                ModifiedDate = r.LastAccessDate,
                TagColor = tags.TryGetValue(clean, out var color) ? color : null,
                FolderColor = r.IsDirectory && folderColors.TryGetValue(clean, out var fColor) ? fColor : null
            };
            _allItems.Add(item);
            _items.Add(item);
        }

        _breadcrumbs.Clear();
        _breadcrumbs.Add(GetRootTitle());
        _breadcrumbs.Add("Son Kullanılanlar");
        if (ItemCountText != null) ItemCountText.Text = _items.Count == 0 ? "Son kullanılan dosya yok" : $"{_items.Count} öğe";
        UpdateNavigationButtons();
    }

    private void LoadTaggedView(string colorHex)
    {
        var server = CloudreveManager.Instance.ActiveServer;
        var tags = OrganizationService.Instance.GetAllTags(server);
        var folderColors = OrganizationService.Instance.GetAllFolderColors(server);
        var recents = OrganizationService.Instance.GetRecents(server);
        var tagName = TagColorDefinition.All.FirstOrDefault(t => t.Hex.Equals(colorHex, StringComparison.OrdinalIgnoreCase))?.Name ?? "Etiketli";

        _allItems.Clear();
        _items.Clear();

        foreach (var kvp in tags.Where(t => t.Value.Equals(colorHex, StringComparison.OrdinalIgnoreCase)))
        {
            var cleanPath = kvp.Key;
            var fileName = Path.GetFileName(cleanPath);
            if (string.IsNullOrEmpty(fileName)) fileName = cleanPath;
            var recentMatch = recents.FirstOrDefault(r => r.Path.Trim('/').Equals(cleanPath, StringComparison.OrdinalIgnoreCase));
            var hasFolderColor = folderColors.TryGetValue(cleanPath, out var fColor);
            var isDir = hasFolderColor || (recentMatch?.IsDirectory ?? false);
            var item = new FileItem
            {
                Name = fileName,
                Path = cleanPath,
                IsDirectory = isDir,
                Size = recentMatch?.Size ?? 0,
                ModifiedDate = recentMatch?.LastAccessDate,
                TagColor = kvp.Value,
                FolderColor = isDir && hasFolderColor ? fColor : null
            };
            _allItems.Add(item);
            _items.Add(item);
        }

        _breadcrumbs.Clear();
        _breadcrumbs.Add(GetRootTitle());
        _breadcrumbs.Add($"Etiket: {tagName}");
        if (ItemCountText != null) ItemCountText.Text = _items.Count == 0 ? "Bu etikete sahip dosya yok" : $"{_items.Count} öğe";
        UpdateNavigationButtons();
    }

    private static Windows.UI.Color ParseColorHex(string hex)
    {
        try
        {
            hex = hex.TrimStart('#');
            if (hex.Length == 6)
            {
                byte r = Convert.ToByte(hex.Substring(0, 2), 16);
                byte g = Convert.ToByte(hex.Substring(2, 2), 16);
                byte b = Convert.ToByte(hex.Substring(4, 2), 16);
                return Windows.UI.Color.FromArgb(255, r, g, b);
            }
            if (hex.Length == 8)
            {
                byte a = Convert.ToByte(hex.Substring(0, 2), 16);
                byte r = Convert.ToByte(hex.Substring(2, 2), 16);
                byte g = Convert.ToByte(hex.Substring(4, 2), 16);
                byte b = Convert.ToByte(hex.Substring(6, 2), 16);
                return Windows.UI.Color.FromArgb(a, r, g, b);
            }
        }
        catch { }
        return Windows.UI.Color.FromArgb(255, 128, 128, 128);
    }

    private void NavView_DragOver(object sender, DragEventArgs e)
    {
        e.AcceptedOperation = DataPackageOperation.Copy;
        e.DragUIOverride.Caption = "Kenar Çubuğuna Sabitle";
        e.DragUIOverride.IsCaptionVisible = true;
        e.DragUIOverride.IsGlyphVisible = true;
    }

    private async void NavView_Drop(object sender, DragEventArgs e)
    {
        try
        {
            if (e.DataView.Properties.TryGetValue("HDrive_Folder_Path", out var pathObj) &&
                pathObj is string path &&
                e.DataView.Properties.TryGetValue("HDrive_Folder_Name", out var nameObj) &&
                nameObj is string name)
            {
                PinFolder(name, path);
                return;
            }

            if (e.DataView.Contains(StandardDataFormats.StorageItems))
            {
                var items = await e.DataView.GetStorageItemsAsync();
                foreach (var storageItem in items)
                {
                    if (storageItem is StorageFolder folder)
                    {
                        PinFolder(folder.Name, folder.Name);
                    }
                }
            }
        }
        catch (Exception ex)
        {
            Debug.WriteLine($"NavView Drop error: {ex.Message}");
        }
    }

    #endregion

    #region Sabit Depolama Kotası (Storage Quota)

    private async Task RefreshStorageQuotaAsync()
    {
        try
        {
            var config = CloudreveManager.Instance.ActiveServer;
            if (config == null) return;
            var client = new WebDAVClient(config);
            var quota = await client.GetQuotaAsync();
            if (quota.HasValue)
            {
                var (used, total) = quota.Value;
                double percent = total > 0 ? ((double)used / total) * 100.0 : 0.0;
                percent = Math.Min(100.0, Math.Max(0.0, percent));

                DispatcherQueue?.TryEnqueue(() =>
                {
                    if (StorageQuotaPercentText != null) StorageQuotaPercentText.Text = $"%{Math.Round(percent)}";
                    if (StorageQuotaProgressBar != null) StorageQuotaProgressBar.Value = percent;
                    if (StorageQuotaDetailText != null) StorageQuotaDetailText.Text = $"{FormatBytes(used)} / {FormatBytes(total)}";

                    if (StorageQuotaProgressBar != null)
                    {
                        if (percent > 90.0)
                        {
                            StorageQuotaProgressBar.Foreground = new SolidColorBrush(Windows.UI.Color.FromArgb(255, 232, 17, 35));
                        }
                        else if (percent > 75.0)
                        {
                            StorageQuotaProgressBar.Foreground = new SolidColorBrush(Windows.UI.Color.FromArgb(255, 247, 99, 12));
                        }
                        else
                        {
                            StorageQuotaProgressBar.Foreground = new SolidColorBrush(Windows.UI.Color.FromArgb(255, 0, 120, 215));
                        }
                    }
                });
            }
            else
            {
                DispatcherQueue?.TryEnqueue(() =>
                {
                    if (StorageQuotaDetailText != null) StorageQuotaDetailText.Text = "Bilgi alınamadı";
                });
            }
        }
        catch (Exception ex)
        {
            Debug.WriteLine($"Quota error: {ex.Message}");
        }
    }

    private static string FormatBytes(long bytes)
    {
        if (bytes < 1024) return $"{bytes} B";
        if (bytes < 1024 * 1024) return $"{(bytes / 1024.0):F1} KB";
        if (bytes < 1024 * 1024 * 1024) return $"{(bytes / (1024.0 * 1024.0)):F1} MB";
        return $"{(bytes / (1024.0 * 1024.0 * 1024.0)):F2} GB";
    }

    private async void RefreshQuotaButton_Click(object sender, RoutedEventArgs e)
    {
        await RefreshStorageQuotaAsync();
    }

    #endregion

    #region Derin Arama (Deep Search)

    private void SearchBox_QuerySubmitted(AutoSuggestBox sender, AutoSuggestBoxQuerySubmittedEventArgs args)
    {
        ApplySearchFilter(args.QueryText);
    }

    private async Task ShowOperationErrorAsync(string title, string message) {
        await new ContentDialog { Title = title, Content = message, CloseButtonText = "Tamam", XamlRoot = Content.XamlRoot }.ShowAsync();
    }

    private async Task PerformDeepSearchAsync(string query)
    {
        _searchCancellation?.Cancel();
        var cancellation = _searchCancellation = new CancellationTokenSource();
        var trimmed = (query ?? "").Trim();
        if (string.IsNullOrEmpty(trimmed)) return;
        var config = CloudreveManager.Instance.ActiveServer;
        if (config == null) return;
        var session = ++_loadSessionId;
        var startPath = _currentPath;
        LoadingRing.IsActive = true;
        var matched = new List<FileItem>();
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var errors = new List<string>();
        var client = new WebDAVClient(config);

        void CollectMatches(IEnumerable<FileItem> items)
        {
            foreach (var item in items)
            {
                if (matched.Count >= 250) break;
                if (item.Name.Contains(trimmed, StringComparison.CurrentCultureIgnoreCase) && seen.Add(item.Path))
                {
                    matched.Add(item);
                }
            }
        }

        try
        {
            await Task.Delay(250, cancellation.Token);
            if (session != _loadSessionId || config.Id != CloudreveManager.Instance.ActiveServer?.Id) return;

            var nativeItems = await client.SearchAllFilesAsync(trimmed, startPath, cancellation.Token);
            if (nativeItems != null)
            {
                if (session != _loadSessionId || config.Id != CloudreveManager.Instance.ActiveServer?.Id) return;
                CollectMatches(nativeItems);
                _deepSearchItems = matched;
                ApplySearchFilter(trimmed);
                ItemCountText.Text = $"{_items.Count} sonuç";
                return;
            }

            var pending = new Queue<string>();
            var visited = new HashSet<string>(StringComparer.Ordinal);
            pending.Enqueue(startPath);
            const int maxFolders = 200;
            const int maxConcurrency = 8;
            var cacheTtl = TimeSpan.FromSeconds(120);
            var lastPublish = DateTime.UtcNow;
            var lastPublishedCount = 0;

            while (pending.Count > 0 && visited.Count < maxFolders && matched.Count < 250)
            {
                cancellation.Token.ThrowIfCancellationRequested();
                var batch = new List<(string Path, string CacheKey)>();
                while (batch.Count < maxConcurrency && pending.Count > 0 && visited.Count < maxFolders)
                {
                    var path = pending.Dequeue();
                    if (visited.Add(path))
                    {
                        batch.Add((path, $"{config.Id}::{path}"));
                    }
                }
                if (batch.Count == 0) break;

                var tasks = batch.Select(async b =>
                {
                    if (_folderSearchCache.TryGetValue(b.CacheKey, out var cached) && (DateTime.UtcNow - cached.CachedAt) < cacheTtl)
                    {
                        return (b.Path, b.CacheKey, Items: (List<FileItem>?)cached.Items, Error: (Exception?)null, FromCache: true);
                    }
                    try
                    {
                        var entries = await client.ListDirectoryAsync(b.Path).WaitAsync(cancellation.Token);
                        return (b.Path, b.CacheKey, Items: (List<FileItem>?)entries, Error: (Exception?)null, FromCache: false);
                    }
                    catch (OperationCanceledException) { throw; }
                    catch (Exception ex)
                    {
                        return (b.Path, b.CacheKey, Items: (List<FileItem>?)null, Error: (Exception?)ex, FromCache: false);
                    }
                });

                var results = await Task.WhenAll(tasks);
                if (session != _loadSessionId || config.Id != CloudreveManager.Instance.ActiveServer?.Id) return;

                foreach (var res in results)
                {
                    if (res.Items != null)
                    {
                        if (!res.FromCache) _folderSearchCache[res.CacheKey] = (DateTime.UtcNow, res.Items);
                        CollectMatches(res.Items);
                        if (visited.Count + pending.Count < maxFolders * 2)
                        {
                            foreach (var folder in res.Items.Where(i => i.IsDirectory))
                            {
                                pending.Enqueue(folder.Path);
                            }
                        }
                    }
                    else if (res.Error != null)
                    {
                        errors.Add(res.Path + ": " + res.Error.Message);
                    }
                }

                var now = DateTime.UtcNow;
                if (matched.Count > lastPublishedCount && (now - lastPublish).TotalMilliseconds >= 350)
                {
                    lastPublish = now;
                    lastPublishedCount = matched.Count;
                    _deepSearchItems = new List<FileItem>(matched);
                    ApplySearchFilter(trimmed);
                    ItemCountText.Text = $"{_items.Count} sonuç · {visited.Count} klasör tarandı";
                }
            }

            _deepSearchItems = new List<FileItem>(matched);
            ApplySearchFilter(trimmed);
            ItemCountText.Text = $"{_items.Count} sonuç" + (errors.Count > 0 ? $" · {errors.Count} klasör okunamadı" : "");
        }
        catch (OperationCanceledException) { }
        finally { if (session == _loadSessionId) LoadingRing.IsActive = false; }
    }

    #endregion

    #endregion
}

public class ExplorerTabState
{
    public string? ServerId { get; set; }
    public string CurrentPath { get; set; } = "";
    public List<string> History { get; set; } = new() { "" };
    public int HistoryIndex { get; set; } = 0;
}
