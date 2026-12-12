//
//  HomeWindowView.swift
//  leanring-buddy
//
//  Root view of the Home window: the settings sidebar (search field, grouped
//  page list or search results, build footer) and the selected page.
//

import SwiftUI

struct HomeWindowRootView: View {
    @ObservedObject var companionManager: CompanionManager
    @ObservedObject var settingsStore: HomeSettingsStore
    @ObservedObject var navigationModel: HomeWindowNavigationModel

    private var pageAvailability: HomeSettingsPageAvailability {
        navigationModel.availability(isDeveloperPageVisible: settingsStore.isDeveloperPageVisible)
    }

    var body: some View {
        HStack(spacing: 0) {
            HomeSettingsSidebar(navigationModel: navigationModel, pageAvailability: pageAvailability)
                .frame(width: 224)

            Rectangle()
                .fill(DS.Colors.borderSubtle)
                .frame(width: 0.5)

            selectedPageContent
                .id(navigationModel.selectedPage)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(DS.Colors.background)
        .onChange(of: pageAvailability) { _, newAvailability in
            // A provider removed (or developer flag turned off) while its page
            // is open: fall back instead of showing an empty pane.
            if !newAvailability.isPageVisible(navigationModel.selectedPage) {
                navigationModel.selectedPage = .general
            }
        }
    }

    @ViewBuilder
    private var selectedPageContent: some View {
        switch navigationModel.selectedPage {
        case .general:
            HomeGeneralSettingsPage(
                companionManager: companionManager,
                settingsStore: settingsStore,
                navigationModel: navigationModel
            )
        case .language:
            HomeLanguageSettingsPage(settingsStore: settingsStore, navigationModel: navigationModel)
        case .voice:
            HomeVoiceSettingsPage(companionManager: companionManager, settingsStore: settingsStore)
        case .microphone:
            HomeMicrophoneSettingsPage(settingsStore: settingsStore)
        case .dictation:
            HomeDictationSettingsPage(
                companionManager: companionManager,
                correctionLearner: companionManager.dictationController.correctionLearner
            )
        case .shortcuts:
            HomeShortcutsSettingsPage(companionManager: companionManager)
        case .cursor:
            HomeCursorSettingsPage(companionManager: companionManager, settingsStore: settingsStore)
        case .agents:
            HomeAgentsSettingsPage(
                settingsStore: settingsStore,
                agentPermissionsProvider: navigationModel.pageProviders.agentPermissions
            )
        case .developer:
            HomeDeveloperSettingsPage(
                companionManager: companionManager,
                agentJobsController: companionManager.agentJobsController,
                settingsStore: settingsStore
            )
        case .account, .billing, .referral, .routines, .memory, .integrations:
            if let pageProvider = navigationModel.pageProviders.pageProvider(for: navigationModel.selectedPage) {
                pageProvider()
            } else {
                // Only reachable for a moment before onChange falls back to General.
                Color.clear
            }
        }
    }
}

// MARK: - Sidebar

private struct HomeSettingsSidebar: View {
    @ObservedObject var navigationModel: HomeWindowNavigationModel
    let pageAvailability: HomeSettingsPageAvailability

    private var searchResults: [HomeSettingsSearchResult] {
        HomeSettingsSearch.results(forQuery: navigationModel.searchQuery, availability: pageAvailability)
    }

    private var isSearching: Bool {
        !HomeSettingsSearch.queryTokens(from: navigationModel.searchQuery).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HomeSettingsSearchField(placeholder: String(localized: "Search settings"), text: $navigationModel.searchQuery)
                .padding(.horizontal, DS.Spacing.md)
                // Clears the window's traffic lights in the transparent title bar.
                .padding(.top, 40)
                .padding(.bottom, DS.Spacing.md)

            ScrollView {
                VStack(alignment: .leading, spacing: DS.Spacing.lg) {
                    if isSearching {
                        searchResultsList
                    } else {
                        groupedPageList
                    }
                }
                .padding(.horizontal, DS.Spacing.sm)
                .padding(.bottom, DS.Spacing.lg)
            }

            buildInfoFooter
        }
        .background(DS.Colors.surface1)
    }

    private var groupedPageList: some View {
        ForEach(pageAvailability.visibleSidebarSections, id: \.group) { sidebarSection in
            VStack(alignment: .leading, spacing: 2) {
                Text(sidebarSection.group.title.uppercased())
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.6)
                    .foregroundColor(DS.Colors.textTertiary)
                    .padding(.horizontal, DS.Spacing.sm)
                    .padding(.bottom, 4)
                ForEach(sidebarSection.pages) { page in
                    HomeSettingsSidebarRow(
                        title: page.title,
                        systemImageName: page.systemImageName,
                        isSelected: navigationModel.selectedPage == page
                    ) {
                        navigationModel.selectedAnchor = nil
                        navigationModel.selectedPage = page
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var searchResultsList: some View {
        if searchResults.isEmpty {
            Text("No settings match.")
                .font(.system(size: 12))
                .foregroundColor(DS.Colors.textTertiary)
                .padding(.horizontal, DS.Spacing.sm)
        } else {
            ForEach(searchResults, id: \.page) { searchResult in
                VStack(alignment: .leading, spacing: 2) {
                    HomeSettingsSidebarRow(
                        title: searchResult.page.title,
                        systemImageName: searchResult.page.systemImageName,
                        isSelected: navigationModel.selectedPage == searchResult.page
                    ) {
                        openSearchResult(searchResult.page)
                    }
                    ForEach(searchResult.matchingRowTitles, id: \.self) { matchingRowTitle in
                        HomeSettingsSearchResultRow(title: matchingRowTitle) {
                            openSearchResult(searchResult.page)
                        }
                    }
                }
            }
        }
    }

    /// Keeps the query so the user can try the next result.
    private func openSearchResult(_ page: HomeSettingsPage) {
        navigationModel.selectedAnchor = nil
        navigationModel.selectedPage = page
    }

    private var buildInfoFooter: some View {
        Text(HomeBuildInfo.footerLabel(infoDictionary: Bundle.main.infoDictionary))
            .font(.system(size: 11))
            .foregroundColor(DS.Colors.textTertiary)
            .textSelection(.enabled)
            .padding(.horizontal, DS.Spacing.lg)
            .padding(.vertical, DS.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(DS.Colors.borderSubtle)
                    .frame(height: 0.5)
            }
    }
}

private struct HomeSettingsSidebarRow: View {
    let title: String
    let systemImageName: String
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.Spacing.sm) {
                Image(systemName: systemImageName)
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 18)
                    .foregroundColor(isSelected ? DS.Colors.accentText : DS.Colors.textTertiary)
                Text(title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                    .foregroundColor(isSelected || isHovered ? DS.Colors.textPrimary : DS.Colors.textSecondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, DS.Spacing.sm)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                    .fill(isSelected ? Color.white.opacity(0.10) : Color.white.opacity(isHovered ? 0.05 : 0))
            )
            .contentShape(RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovering in
            isHovered = isHovering
        }
        .pointerCursor()
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .animation(.easeOut(duration: DS.Animation.fast), value: isHovered)
    }
}

/// A matching row title under a page in the search results.
private struct HomeSettingsSearchResultRow: View {
    let title: String
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12))
                .foregroundColor(isHovered ? DS.Colors.textPrimary : DS.Colors.textSecondary)
                .lineLimit(2)
                .padding(.leading, 34)
                .padding(.trailing, DS.Spacing.sm)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                        .fill(Color.white.opacity(isHovered ? 0.05 : 0))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering in
            isHovered = isHovering
        }
        .pointerCursor()
    }
}
