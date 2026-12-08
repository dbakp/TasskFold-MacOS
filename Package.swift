// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "TaskfoldCore",
    platforms: [.macOS("15.0")],
    products: [.library(name: "TaskfoldCore", targets: ["TaskfoldCore"])],
    targets: [
        .target(
            name: "TaskfoldCore",
            path: "Taskfold/Core",
            exclude: ["Store.swift", "PlanningStore.swift", "DayPlanStore.swift", "OnDeviceAIStore.swift", "HabitStore.swift", "WeeklyReviewStore.swift", "Intents.swift", "SystemIntegration.swift", "WidgetActionTestPanel.swift"],
            sources: ["PreservingJSON.swift", "Brand.swift", "Planning.swift", "DayPlan.swift", "Briefing.swift", "CraftMoments.swift", "Habits.swift", "CalendarBlocksController.swift", "CalendarBlockEventKit.swift", "CalendarBlocks.swift", "CalendarLink.swift", "SchedulePlan.swift", "ActualTime.swift", "Pomodoro.swift", "WearableReceipts.swift", "EmailCapture.swift", "WebhookAccess.swift", "AutomationAccess.swift", "AgentAccess.swift", "TeamProjectAccess.swift", "TeamWorkspace.swift", "TeamTaskRecipients.swift", "TeamTaskLabels.swift", "TeamTaskReminders.swift", "TeamTaskRecurrence.swift", "TeamOrganization.swift", "TeamOrganizationCommand.swift", "TeamProjectManagement.swift", "TeamTemplateLibrary.swift", "TeamTemplateCommands.swift", "TeamWorkflowRunCommands.swift", "TeamTaskMove.swift", "TeamProjectAdoption.swift", "ProjectFilePreparation.swift", "TeamCompletion.swift", "TeamCompletionDraft.swift", "TeamTaskBatch.swift", "AccountRemoval.swift", "LocationPlaceStore.swift", "LocationReminders.swift", "HolidayCalendar.swift", "ReminderIntervalSchedule.swift", "ProjectMemberReads.swift", "OnDeviceAssistance.swift", "PrivacyFacts.swift", "FilterAssistance.swift", "TaskBreakdown.swift", "BrainDump.swift", "LiveCapture.swift", "SmartReschedule.swift", "WeeklyReview.swift", "VoiceDraft.swift", "RowGesture.swift", "PrintDocument.swift", "ReviewedTaskOutput.swift", "TaskPrintRenderer.swift", "NoteMarkup.swift", "NoteFormatting.swift", "SharedCapture.swift", "SharedCapturePlan.swift", "TaskTree.swift", "LegacySubtaskConversion.swift", "ChildRowSatellites.swift", "ProjectWorkflows.swift", "CapturePresentation.swift", "TodoistImport.swift", "Imports/ImportPreview.swift", "Imports/RemindersImport.swift", "Imports/TickTickImport.swift", "Imports/ThingsImport.swift", "ReminderDevices.swift", "ProjectPulseWidget.swift", "TaskActivity.swift", "Momentum.swift", "TaskFileUpload.swift", "SharedComments.swift", "AudioComments.swift", "AudioCommentDecoding.swift", "AudioCommentPending.swift", "AudioCommentPublishing.swift", "AudioCommentVault.swift", "FocusWidget.swift", "FocusSession.swift", "CommandRanking.swift", "NowNext.swift", "HandoffActivity.swift", "QuickPlanningCompletion.swift", "QuickReferenceCompletion.swift", "Recurrence.swift", "PinnedNotes.swift", "InboxReview.swift", "Models.swift", "Onboarding.swift", "TaskDependencies.swift", "WidgetActions.swift", "WidgetCompletion.swift", "Backend.swift", "SyncScheduling.swift", "Filters.swift", "Planner.swift", "LayoutGrid.swift", "CalendarEvents.swift", "CloudCalendars.swift", "CalendarCredentials.swift", "CalendarLinksFixture.swift", "Backups.swift", "Reminders.swift", "SpotlightIndexing.swift", "FocusFilter.swift", "IntentLogic.swift", "SystemControls.swift"]
        ),
        .target(
            name: "WidgetModel",
            dependencies: ["TaskfoldCore"],
            path: "TaskfoldWidgets",
            exclude: ["Info.plist", "TaskfoldWidgets.entitlements"],
            sources: ["TaskfoldWidgets.swift"],
            swiftSettings: [.define("WIDGET_MODEL_TESTING")]
        ),
        .target(
            name: "MCPProtocolModel",
            path: "Taskfold/Agents",
            sources: ["MCPProtocol.swift"]
        ),
        .target(
            name: "AgentTextModel",
            dependencies: ["TaskfoldCore"],
            path: "Taskfold/Agents",
            sources: ["AgentText.swift"]
        ),
        .target(
            name: "QuickAddShortcutModel",
            path: "Taskfold/GlobalQuickAdd",
            sources: ["QuickAddShortcut.swift"]
        ),
        .target(
            name: "InspectorTextSaveModel",
            path: "Taskfold/Views",
            sources: ["InspectorTextSave.swift"]
        ),
        .target(
            name: "BoardEdgeScrollModel",
            path: "Taskfold/Views",
            sources: ["BoardEdgeScroll.swift"]
        ),
        .target(
            name: "ProfileInitialsModel",
            path: "Taskfold/Views",
            sources: ["ProfileInitials.swift"]
        ),
        .testTarget(name: "TaskfoldCoreTests", dependencies: ["TaskfoldCore", "BoardEdgeScrollModel", "ProfileInitialsModel", "WidgetModel", "QuickAddShortcutModel", "InspectorTextSaveModel", "MCPProtocolModel", "AgentTextModel"], path: "TaskfoldTests", resources: [.copy("Fixtures")])
    ]
)
