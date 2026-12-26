import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart' as intl;

import 'app_localizations_en.dart';
import 'app_localizations_zh.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of AppLocalizations
/// returned by `AppLocalizations.of(context)`.
///
/// Applications need to include `AppLocalizations.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'l10n/app_localizations.dart';
///
/// return MaterialApp(
///   localizationsDelegates: AppLocalizations.localizationsDelegates,
///   supportedLocales: AppLocalizations.supportedLocales,
///   home: MyApplicationHome(),
/// );
/// ```
///
/// ## Update pubspec.yaml
///
/// Please make sure to update your pubspec.yaml to include the following
/// packages:
///
/// ```yaml
/// dependencies:
///   # Internationalization support.
///   flutter_localizations:
///     sdk: flutter
///   intl: any # Use the pinned version from flutter_localizations
///
///   # Rest of dependencies
/// ```
///
/// ## iOS Applications
///
/// iOS applications define key application metadata, including supported
/// locales, in an Info.plist file that is built into the application bundle.
/// To configure the locales supported by your app, you’ll need to edit this
/// file.
///
/// First, open your project’s ios/Runner.xcworkspace Xcode workspace file.
/// Then, in the Project Navigator, open the Info.plist file under the Runner
/// project’s Runner folder.
///
/// Next, select the Information Property List item, select Add Item from the
/// Editor menu, then select Localizations from the pop-up menu.
///
/// Select and expand the newly-created Localizations item then, for each
/// locale your application supports, add a new item and select the locale
/// you wish to add from the pop-up menu in the Value field. This list should
/// be consistent with the languages listed in the AppLocalizations.supportedLocales
/// property.
abstract class AppLocalizations {
  AppLocalizations(String locale)
    : localeName = intl.Intl.canonicalizedLocale(locale.toString());

  final String localeName;

  static AppLocalizations of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations)!;
  }

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  /// A list of this localizations delegate along with the default localizations
  /// delegates.
  ///
  /// Returns a list of localizations delegates containing this delegate along with
  /// GlobalMaterialLocalizations.delegate, GlobalCupertinoLocalizations.delegate,
  /// and GlobalWidgetsLocalizations.delegate.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates =
      <LocalizationsDelegate<dynamic>>[
        delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[
    Locale('en'),
    Locale('zh'),
  ];

  /// No description provided for @appName.
  ///
  /// In en, this message translates to:
  /// **'Shuttle'**
  String get appName;

  /// No description provided for @settings.
  ///
  /// In en, this message translates to:
  /// **'Settings'**
  String get settings;

  /// No description provided for @thisDevice.
  ///
  /// In en, this message translates to:
  /// **'This device'**
  String get thisDevice;

  /// No description provided for @deviceName.
  ///
  /// In en, this message translates to:
  /// **'Device name'**
  String get deviceName;

  /// No description provided for @roomName.
  ///
  /// In en, this message translates to:
  /// **'Room name'**
  String get roomName;

  /// No description provided for @roomNameHint.
  ///
  /// In en, this message translates to:
  /// **'Devices with the same room name chat and share files together'**
  String get roomNameHint;

  /// No description provided for @chatRoom.
  ///
  /// In en, this message translates to:
  /// **'Chat room'**
  String get chatRoom;

  /// No description provided for @roomTotalCount.
  ///
  /// In en, this message translates to:
  /// **'{count} total'**
  String roomTotalCount(int count);

  /// No description provided for @roomUnreadCount.
  ///
  /// In en, this message translates to:
  /// **'{count} unread'**
  String roomUnreadCount(int count);

  /// No description provided for @delete.
  ///
  /// In en, this message translates to:
  /// **'Delete'**
  String get delete;

  /// No description provided for @roomOnlineMembers.
  ///
  /// In en, this message translates to:
  /// **'{count} online in room'**
  String roomOnlineMembers(int count);

  /// No description provided for @roomEmpty.
  ///
  /// In en, this message translates to:
  /// **'No messages yet. Say hello!'**
  String get roomEmpty;

  /// No description provided for @roomEmptyHint.
  ///
  /// In en, this message translates to:
  /// **'Messages and files shared in this room will appear here.'**
  String get roomEmptyHint;

  /// No description provided for @roomInputHint.
  ///
  /// In en, this message translates to:
  /// **'Message the room…'**
  String get roomInputHint;

  /// No description provided for @noRoomMembers.
  ///
  /// In en, this message translates to:
  /// **'No one else is online in this room'**
  String get noRoomMembers;

  /// No description provided for @roomSendFailed.
  ///
  /// In en, this message translates to:
  /// **'Failed to send'**
  String get roomSendFailed;

  /// No description provided for @waitingForPeer.
  ///
  /// In en, this message translates to:
  /// **'Waiting for device to reconnect…'**
  String get waitingForPeer;

  /// No description provided for @you.
  ///
  /// In en, this message translates to:
  /// **'You'**
  String get you;

  /// No description provided for @downloadFolder.
  ///
  /// In en, this message translates to:
  /// **'Download folder'**
  String get downloadFolder;

  /// No description provided for @autoAccept.
  ///
  /// In en, this message translates to:
  /// **'Auto-accept incoming files'**
  String get autoAccept;

  /// No description provided for @autoAcceptSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Skip the confirmation prompt'**
  String get autoAcceptSubtitle;

  /// No description provided for @parallelConnections.
  ///
  /// In en, this message translates to:
  /// **'Parallel connections'**
  String get parallelConnections;

  /// No description provided for @parallelConnectionsHint.
  ///
  /// In en, this message translates to:
  /// **'More connections can saturate fast networks; 8 is a good default.'**
  String get parallelConnectionsHint;

  /// No description provided for @save.
  ///
  /// In en, this message translates to:
  /// **'Save'**
  String get save;

  /// No description provided for @language.
  ///
  /// In en, this message translates to:
  /// **'Language'**
  String get language;

  /// No description provided for @languageSystem.
  ///
  /// In en, this message translates to:
  /// **'System'**
  String get languageSystem;

  /// No description provided for @languageChinese.
  ///
  /// In en, this message translates to:
  /// **'中文'**
  String get languageChinese;

  /// No description provided for @languageEnglish.
  ///
  /// In en, this message translates to:
  /// **'English'**
  String get languageEnglish;

  /// No description provided for @devicesTab.
  ///
  /// In en, this message translates to:
  /// **'Devices'**
  String get devicesTab;

  /// No description provided for @nearbyDevices.
  ///
  /// In en, this message translates to:
  /// **'Nearby devices'**
  String get nearbyDevices;

  /// No description provided for @noDevicesHint.
  ///
  /// In en, this message translates to:
  /// **'Make sure the other device is on the same network, or add it manually.'**
  String get noDevicesHint;

  /// No description provided for @scanningLan.
  ///
  /// In en, this message translates to:
  /// **'Scanning the local network…'**
  String get scanningLan;

  /// No description provided for @searchingDevices.
  ///
  /// In en, this message translates to:
  /// **'Searching for devices…'**
  String get searchingDevices;

  /// No description provided for @noDevicesFound.
  ///
  /// In en, this message translates to:
  /// **'No devices found'**
  String get noDevicesFound;

  /// No description provided for @scanBackedOff.
  ///
  /// In en, this message translates to:
  /// **'No devices found. Background scanning is now less frequent.'**
  String get scanBackedOff;

  /// No description provided for @scanNow.
  ///
  /// In en, this message translates to:
  /// **'Scan for devices'**
  String get scanNow;

  /// No description provided for @scanMode.
  ///
  /// In en, this message translates to:
  /// **'Discovery scan'**
  String get scanMode;

  /// No description provided for @scanModeAlways.
  ///
  /// In en, this message translates to:
  /// **'Always'**
  String get scanModeAlways;

  /// No description provided for @scanModeFast.
  ///
  /// In en, this message translates to:
  /// **'Fast'**
  String get scanModeFast;

  /// No description provided for @scanModeMedium.
  ///
  /// In en, this message translates to:
  /// **'Medium'**
  String get scanModeMedium;

  /// No description provided for @scanModeSlow.
  ///
  /// In en, this message translates to:
  /// **'Slow'**
  String get scanModeSlow;

  /// No description provided for @scanModeAlwaysDesc.
  ///
  /// In en, this message translates to:
  /// **'Keep scanning continuously (every 1 s).'**
  String get scanModeAlwaysDesc;

  /// No description provided for @scanModeFastDesc.
  ///
  /// In en, this message translates to:
  /// **'Scan every 1 s for the first minute, then every 5 s.'**
  String get scanModeFastDesc;

  /// No description provided for @scanModeMediumDesc.
  ///
  /// In en, this message translates to:
  /// **'Scan every 1 s for the first 30 s, then every 15 s.'**
  String get scanModeMediumDesc;

  /// No description provided for @scanModeSlowDesc.
  ///
  /// In en, this message translates to:
  /// **'Scan every 1 s for the first 15 s, then every 30 s.'**
  String get scanModeSlowDesc;

  /// No description provided for @onlineCount.
  ///
  /// In en, this message translates to:
  /// **'{count} online'**
  String onlineCount(int count);

  /// No description provided for @offline.
  ///
  /// In en, this message translates to:
  /// **'Offline'**
  String get offline;

  /// No description provided for @sendFiles.
  ///
  /// In en, this message translates to:
  /// **'Send files'**
  String get sendFiles;

  /// No description provided for @sendFolder.
  ///
  /// In en, this message translates to:
  /// **'Send a folder'**
  String get sendFolder;

  /// No description provided for @transfers.
  ///
  /// In en, this message translates to:
  /// **'Transfers'**
  String get transfers;

  /// No description provided for @noTransfers.
  ///
  /// In en, this message translates to:
  /// **'No transfers yet'**
  String get noTransfers;

  /// No description provided for @noTransfersHint.
  ///
  /// In en, this message translates to:
  /// **'Sent and received files will show up here.'**
  String get noTransfersHint;

  /// No description provided for @completedSize.
  ///
  /// In en, this message translates to:
  /// **'Completed · {size}'**
  String completedSize(String size);

  /// No description provided for @progressLine.
  ///
  /// In en, this message translates to:
  /// **'{done} / {total} · {speed}'**
  String progressLine(String done, String total, String speed);

  /// No description provided for @transferFailed.
  ///
  /// In en, this message translates to:
  /// **'Transfer failed'**
  String get transferFailed;

  /// No description provided for @cancelled.
  ///
  /// In en, this message translates to:
  /// **'Cancelled'**
  String get cancelled;

  /// No description provided for @sentTo.
  ///
  /// In en, this message translates to:
  /// **'To {name}'**
  String sentTo(String name);

  /// No description provided for @receivedFrom.
  ///
  /// In en, this message translates to:
  /// **'From {name}'**
  String receivedFrom(String name);

  /// No description provided for @cancel.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get cancel;

  /// No description provided for @openFolder.
  ///
  /// In en, this message translates to:
  /// **'Show in folder'**
  String get openFolder;

  /// No description provided for @filesCount.
  ///
  /// In en, this message translates to:
  /// **'{count} files'**
  String filesCount(int count);

  /// No description provided for @incomingTitle.
  ///
  /// In en, this message translates to:
  /// **'Files from {name}'**
  String incomingTitle(String name);

  /// No description provided for @incomingSummary.
  ///
  /// In en, this message translates to:
  /// **'{count} files · {size}'**
  String incomingSummary(int count, String size);

  /// No description provided for @decline.
  ///
  /// In en, this message translates to:
  /// **'Decline'**
  String get decline;

  /// No description provided for @accept.
  ///
  /// In en, this message translates to:
  /// **'Accept'**
  String get accept;

  /// No description provided for @coreStartFailed.
  ///
  /// In en, this message translates to:
  /// **'Core failed to start'**
  String get coreStartFailed;

  /// No description provided for @dropToStage.
  ///
  /// In en, this message translates to:
  /// **'Drop to add to staging'**
  String get dropToStage;

  /// No description provided for @dropToStageHint.
  ///
  /// In en, this message translates to:
  /// **'Files are staged first; choose a device or the chat room to start sending.'**
  String get dropToStageHint;

  /// No description provided for @settingsTooltip.
  ///
  /// In en, this message translates to:
  /// **'Settings'**
  String get settingsTooltip;

  /// No description provided for @stagingArea.
  ///
  /// In en, this message translates to:
  /// **'Staging area'**
  String get stagingArea;

  /// No description provided for @stagingEmptySubtitle.
  ///
  /// In en, this message translates to:
  /// **'Drop files here, then choose a device to send them.'**
  String get stagingEmptySubtitle;

  /// No description provided for @dropFilesHere.
  ///
  /// In en, this message translates to:
  /// **'Drop files or folders here'**
  String get dropFilesHere;

  /// No description provided for @stagingEmptyHint.
  ///
  /// In en, this message translates to:
  /// **'Drag files in from your computer or phone, or add them from this device. Nothing is sent until you choose a recipient.'**
  String get stagingEmptyHint;

  /// No description provided for @addFiles.
  ///
  /// In en, this message translates to:
  /// **'Add files'**
  String get addFiles;

  /// No description provided for @addFolder.
  ///
  /// In en, this message translates to:
  /// **'Add folder'**
  String get addFolder;

  /// No description provided for @folder.
  ///
  /// In en, this message translates to:
  /// **'Folder'**
  String get folder;

  /// No description provided for @remove.
  ///
  /// In en, this message translates to:
  /// **'Remove'**
  String get remove;

  /// No description provided for @clearStaging.
  ///
  /// In en, this message translates to:
  /// **'Clear staging area'**
  String get clearStaging;

  /// No description provided for @stagedSummary.
  ///
  /// In en, this message translates to:
  /// **'{count} item(s) · {size}'**
  String stagedSummary(int count, String size);

  /// No description provided for @stagedAdded.
  ///
  /// In en, this message translates to:
  /// **'Added {count} item(s) to staging'**
  String stagedAdded(int count);

  /// No description provided for @stagedNothingAdded.
  ///
  /// In en, this message translates to:
  /// **'Nothing was added — the file may be unavailable or already staged'**
  String get stagedNothingAdded;

  /// No description provided for @sendToDevice.
  ///
  /// In en, this message translates to:
  /// **'Send to device…'**
  String get sendToDevice;

  /// No description provided for @sendToNamedDevice.
  ///
  /// In en, this message translates to:
  /// **'Send to {name}'**
  String sendToNamedDevice(String name);

  /// No description provided for @sendToChatRoom.
  ///
  /// In en, this message translates to:
  /// **'Send to chat room'**
  String get sendToChatRoom;

  /// No description provided for @about.
  ///
  /// In en, this message translates to:
  /// **'About'**
  String get about;

  /// No description provided for @aboutTitle.
  ///
  /// In en, this message translates to:
  /// **'About Shuttle'**
  String get aboutTitle;

  /// No description provided for @aboutSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Version, license and source code'**
  String get aboutSubtitle;

  /// No description provided for @aboutDescription.
  ///
  /// In en, this message translates to:
  /// **'A local-first LAN file transfer and chat app with a Rust networking core and a Flutter UI.'**
  String get aboutDescription;

  /// No description provided for @versionLabel.
  ///
  /// In en, this message translates to:
  /// **'Version {version}'**
  String versionLabel(String version);

  /// No description provided for @githubRepository.
  ///
  /// In en, this message translates to:
  /// **'GitHub repository'**
  String get githubRepository;

  /// No description provided for @licenseLabel.
  ///
  /// In en, this message translates to:
  /// **'License'**
  String get licenseLabel;

  /// No description provided for @licenseValue.
  ///
  /// In en, this message translates to:
  /// **'GNU General Public License v3.0'**
  String get licenseValue;

  /// No description provided for @techStack.
  ///
  /// In en, this message translates to:
  /// **'Technology'**
  String get techStack;

  /// No description provided for @techStackValue.
  ///
  /// In en, this message translates to:
  /// **'Rust core · Flutter UI'**
  String get techStackValue;

  /// No description provided for @aboutCredit.
  ///
  /// In en, this message translates to:
  /// **'Vibe-coded with DeepSeek V4.1 Flash 1214 / OpenCode / HITL.'**
  String get aboutCredit;

  /// No description provided for @openRepository.
  ///
  /// In en, this message translates to:
  /// **'Open GitHub'**
  String get openRepository;

  /// No description provided for @copyLink.
  ///
  /// In en, this message translates to:
  /// **'Copy link'**
  String get copyLink;

  /// No description provided for @linkCopied.
  ///
  /// In en, this message translates to:
  /// **'Link copied'**
  String get linkCopied;

  /// No description provided for @linkOpenFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not open {url}'**
  String linkOpenFailed(String url);

  /// No description provided for @sendingItems.
  ///
  /// In en, this message translates to:
  /// **'Sending {count} item(s) to {name}'**
  String sendingItems(int count, String name);

  /// No description provided for @sendingFolder.
  ///
  /// In en, this message translates to:
  /// **'Sending folder \"{folder}\" to {name}'**
  String sendingFolder(String folder, String name);

  /// No description provided for @sendingTo.
  ///
  /// In en, this message translates to:
  /// **'Sending to {name}'**
  String sendingTo(String name);

  /// No description provided for @noOnlineDevices.
  ///
  /// In en, this message translates to:
  /// **'No online devices to send to'**
  String get noOnlineDevices;

  /// No description provided for @sendItemsTo.
  ///
  /// In en, this message translates to:
  /// **'Send {count} item(s) to…'**
  String sendItemsTo(int count);

  /// No description provided for @sendText.
  ///
  /// In en, this message translates to:
  /// **'Send text'**
  String get sendText;

  /// No description provided for @composeText.
  ///
  /// In en, this message translates to:
  /// **'Write text'**
  String get composeText;

  /// No description provided for @edit.
  ///
  /// In en, this message translates to:
  /// **'Edit'**
  String get edit;

  /// No description provided for @text.
  ///
  /// In en, this message translates to:
  /// **'Text'**
  String get text;

  /// No description provided for @pasteAndSend.
  ///
  /// In en, this message translates to:
  /// **'Paste & send'**
  String get pasteAndSend;

  /// No description provided for @paste.
  ///
  /// In en, this message translates to:
  /// **'Paste'**
  String get paste;

  /// No description provided for @copy.
  ///
  /// In en, this message translates to:
  /// **'Copy'**
  String get copy;

  /// No description provided for @copied.
  ///
  /// In en, this message translates to:
  /// **'Copied to clipboard'**
  String get copied;

  /// No description provided for @clipboardEmpty.
  ///
  /// In en, this message translates to:
  /// **'Clipboard is empty'**
  String get clipboardEmpty;

  /// No description provided for @textTooLarge.
  ///
  /// In en, this message translates to:
  /// **'Text is too large (max 1 MB)'**
  String get textTooLarge;

  /// No description provided for @noTexts.
  ///
  /// In en, this message translates to:
  /// **'No text yet'**
  String get noTexts;

  /// No description provided for @noTextsHint.
  ///
  /// In en, this message translates to:
  /// **'Send text snippets or paste from the clipboard.'**
  String get noTextsHint;

  /// No description provided for @textHint.
  ///
  /// In en, this message translates to:
  /// **'Type or paste text…'**
  String get textHint;

  /// No description provided for @clear.
  ///
  /// In en, this message translates to:
  /// **'Clear'**
  String get clear;

  /// No description provided for @chooseDevice.
  ///
  /// In en, this message translates to:
  /// **'Choose a device'**
  String get chooseDevice;

  /// No description provided for @send.
  ///
  /// In en, this message translates to:
  /// **'Send'**
  String get send;

  /// No description provided for @sendTextTitle.
  ///
  /// In en, this message translates to:
  /// **'Send text to {name}'**
  String sendTextTitle(String name);

  /// No description provided for @addDevice.
  ///
  /// In en, this message translates to:
  /// **'Add device manually'**
  String get addDevice;

  /// No description provided for @addDeviceHint.
  ///
  /// In en, this message translates to:
  /// **'IP address, e.g. 192.168.1.5 or 192.168.1.5:53318'**
  String get addDeviceHint;

  /// No description provided for @addDeviceHelp.
  ///
  /// In en, this message translates to:
  /// **'For routed/VPN peers that broadcast discovery cannot reach. Default port is 53318.'**
  String get addDeviceHelp;

  /// No description provided for @addDeviceRequested.
  ///
  /// In en, this message translates to:
  /// **'Probing {address}'**
  String addDeviceRequested(String address);

  /// No description provided for @addDeviceInvalid.
  ///
  /// In en, this message translates to:
  /// **'Invalid address'**
  String get addDeviceInvalid;

  /// No description provided for @add.
  ///
  /// In en, this message translates to:
  /// **'Add'**
  String get add;

  /// No description provided for @clearHistory.
  ///
  /// In en, this message translates to:
  /// **'Clear transfer history'**
  String get clearHistory;

  /// No description provided for @retry.
  ///
  /// In en, this message translates to:
  /// **'Retry'**
  String get retry;

  /// No description provided for @transferInterrupted.
  ///
  /// In en, this message translates to:
  /// **'Transfer interrupted'**
  String get transferInterrupted;

  /// No description provided for @openFile.
  ///
  /// In en, this message translates to:
  /// **'Open file'**
  String get openFile;

  /// No description provided for @trustDevice.
  ///
  /// In en, this message translates to:
  /// **'Trust this device'**
  String get trustDevice;

  /// No description provided for @trustDeviceHint.
  ///
  /// In en, this message translates to:
  /// **'Automatically accept future files from this device'**
  String get trustDeviceHint;

  /// No description provided for @trustedDevices.
  ///
  /// In en, this message translates to:
  /// **'Trusted devices'**
  String get trustedDevices;

  /// No description provided for @noTrustedDevices.
  ///
  /// In en, this message translates to:
  /// **'No trusted devices yet'**
  String get noTrustedDevices;

  /// No description provided for @organizeBySender.
  ///
  /// In en, this message translates to:
  /// **'Group files by sender'**
  String get organizeBySender;

  /// No description provided for @organizeBySenderSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Save incoming files into a subfolder named after the sending device'**
  String get organizeBySenderSubtitle;

  /// No description provided for @receiveSizeLimit.
  ///
  /// In en, this message translates to:
  /// **'Max receive size per transfer'**
  String get receiveSizeLimit;

  /// No description provided for @receiveSizeUnlimited.
  ///
  /// In en, this message translates to:
  /// **'Unlimited'**
  String get receiveSizeUnlimited;

  /// No description provided for @receiveSizeMb.
  ///
  /// In en, this message translates to:
  /// **'{size}'**
  String receiveSizeMb(String size);

  /// No description provided for @roomMenuExport.
  ///
  /// In en, this message translates to:
  /// **'Export chat history'**
  String get roomMenuExport;

  /// No description provided for @roomMenuClear.
  ///
  /// In en, this message translates to:
  /// **'Clear chat history'**
  String get roomMenuClear;

  /// No description provided for @roomExported.
  ///
  /// In en, this message translates to:
  /// **'Exported to {path}'**
  String roomExported(String path);

  /// No description provided for @roomClearConfirmTitle.
  ///
  /// In en, this message translates to:
  /// **'Clear chat history?'**
  String get roomClearConfirmTitle;

  /// No description provided for @roomClearConfirmBody.
  ///
  /// In en, this message translates to:
  /// **'This removes local room history and syncs the deletion to online room members.'**
  String get roomClearConfirmBody;

  /// No description provided for @roomCleared.
  ///
  /// In en, this message translates to:
  /// **'Chat history cleared'**
  String get roomCleared;

  /// No description provided for @pause.
  ///
  /// In en, this message translates to:
  /// **'Pause'**
  String get pause;

  /// No description provided for @resume.
  ///
  /// In en, this message translates to:
  /// **'Resume'**
  String get resume;

  /// No description provided for @paused.
  ///
  /// In en, this message translates to:
  /// **'Paused'**
  String get paused;

  /// No description provided for @pairDevices.
  ///
  /// In en, this message translates to:
  /// **'Pair with QR'**
  String get pairDevices;

  /// No description provided for @qrHint.
  ///
  /// In en, this message translates to:
  /// **'Have the other device scan this code from \"Pair with QR\", or scan theirs below.'**
  String get qrHint;

  /// No description provided for @scanQrCode.
  ///
  /// In en, this message translates to:
  /// **'Scan QR code'**
  String get scanQrCode;

  /// No description provided for @noLocalAddresses.
  ///
  /// In en, this message translates to:
  /// **'No usable local addresses'**
  String get noLocalAddresses;

  /// No description provided for @qrInvalid.
  ///
  /// In en, this message translates to:
  /// **'Unrecognized QR code'**
  String get qrInvalid;

  /// No description provided for @qrScanning.
  ///
  /// In en, this message translates to:
  /// **'Align the QR code within the frame'**
  String get qrScanning;

  /// No description provided for @pairAdded.
  ///
  /// In en, this message translates to:
  /// **'Added {count} address(es)'**
  String pairAdded(int count);

  /// No description provided for @localsendTitle.
  ///
  /// In en, this message translates to:
  /// **'LocalSend compatibility'**
  String get localsendTitle;

  /// No description provided for @localsendOpen.
  ///
  /// In en, this message translates to:
  /// **'LocalSend compatibility'**
  String get localsendOpen;

  /// No description provided for @localsendDescription.
  ///
  /// In en, this message translates to:
  /// **'Isolated LocalSend v2 basic file transfer mode. It runs only while this page is open; closing the page stops its server, discovery and transfers completely.'**
  String get localsendDescription;

  /// No description provided for @localsendIsolationNote.
  ///
  /// In en, this message translates to:
  /// **'Independent from Shuttle: Shuttle peers, chat rooms, history and settings are neither shared nor modified.'**
  String get localsendIsolationNote;

  /// No description provided for @localsendRunningOnPort.
  ///
  /// In en, this message translates to:
  /// **'Running · port {port}'**
  String localsendRunningOnPort(int port);

  /// No description provided for @localsendStopped.
  ///
  /// In en, this message translates to:
  /// **'Stopped'**
  String get localsendStopped;

  /// No description provided for @localsendStarting.
  ///
  /// In en, this message translates to:
  /// **'Starting…'**
  String get localsendStarting;

  /// No description provided for @localsendStartFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not start LocalSend compatibility'**
  String get localsendStartFailed;

  /// No description provided for @localsendRetry.
  ///
  /// In en, this message translates to:
  /// **'Retry'**
  String get localsendRetry;

  /// No description provided for @localsendFingerprint.
  ///
  /// In en, this message translates to:
  /// **'Fingerprint'**
  String get localsendFingerprint;

  /// No description provided for @localsendDevices.
  ///
  /// In en, this message translates to:
  /// **'LocalSend devices'**
  String get localsendDevices;

  /// No description provided for @localsendDevicesHint.
  ///
  /// In en, this message translates to:
  /// **'Basic file transfer with LocalSend v2 devices on the same LAN.'**
  String get localsendDevicesHint;

  /// No description provided for @localsendNoDevices.
  ///
  /// In en, this message translates to:
  /// **'No LocalSend devices found'**
  String get localsendNoDevices;

  /// No description provided for @localsendNoDevicesHint.
  ///
  /// In en, this message translates to:
  /// **'Open LocalSend on another device on the same network, or add its address manually.'**
  String get localsendNoDevicesHint;

  /// No description provided for @localsendAddByAddress.
  ///
  /// In en, this message translates to:
  /// **'Add by address'**
  String get localsendAddByAddress;

  /// No description provided for @localsendAddressHint.
  ///
  /// In en, this message translates to:
  /// **'IP address or host'**
  String get localsendAddressHint;

  /// No description provided for @localsendAdd.
  ///
  /// In en, this message translates to:
  /// **'Add'**
  String get localsendAdd;

  /// No description provided for @localsendInvalidAddress.
  ///
  /// In en, this message translates to:
  /// **'Enter a valid address'**
  String get localsendInvalidAddress;

  /// No description provided for @localsendAddedAddress.
  ///
  /// In en, this message translates to:
  /// **'Looking for {address}'**
  String localsendAddedAddress(String address);

  /// No description provided for @localsendSendFiles.
  ///
  /// In en, this message translates to:
  /// **'Send files'**
  String get localsendSendFiles;

  /// No description provided for @localsendSendFilesTo.
  ///
  /// In en, this message translates to:
  /// **'Send files to {name}'**
  String localsendSendFilesTo(String name);

  /// No description provided for @localsendNoFiles.
  ///
  /// In en, this message translates to:
  /// **'No files selected'**
  String get localsendNoFiles;

  /// No description provided for @localsendSendingTo.
  ///
  /// In en, this message translates to:
  /// **'Sending {count} file(s) to {name}'**
  String localsendSendingTo(int count, String name);

  /// No description provided for @localsendSendFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not start transfer: {error}'**
  String localsendSendFailed(String error);

  /// No description provided for @localsendIncoming.
  ///
  /// In en, this message translates to:
  /// **'Incoming LocalSend request'**
  String get localsendIncoming;

  /// No description provided for @localsendIncomingFrom.
  ///
  /// In en, this message translates to:
  /// **'{name} wants to send {count} file(s) ({size})'**
  String localsendIncomingFrom(String name, int count, String size);

  /// No description provided for @localsendIncomingHint.
  ///
  /// In en, this message translates to:
  /// **'Files will be saved to {dir}'**
  String localsendIncomingHint(String dir);

  /// No description provided for @localsendAccept.
  ///
  /// In en, this message translates to:
  /// **'Accept'**
  String get localsendAccept;

  /// No description provided for @localsendDecline.
  ///
  /// In en, this message translates to:
  /// **'Decline'**
  String get localsendDecline;

  /// No description provided for @localsendTransfers.
  ///
  /// In en, this message translates to:
  /// **'Transfers'**
  String get localsendTransfers;

  /// No description provided for @localsendNoTransfers.
  ///
  /// In en, this message translates to:
  /// **'No LocalSend transfers'**
  String get localsendNoTransfers;

  /// No description provided for @localsendNoTransfersHint.
  ///
  /// In en, this message translates to:
  /// **'Files sent or received in this LocalSend session appear here.'**
  String get localsendNoTransfersHint;

  /// No description provided for @localsendSentTo.
  ///
  /// In en, this message translates to:
  /// **'Sent to {name}'**
  String localsendSentTo(String name);

  /// No description provided for @localsendReceivedFrom.
  ///
  /// In en, this message translates to:
  /// **'Received from {name}'**
  String localsendReceivedFrom(String name);

  /// No description provided for @localsendStatusWaiting.
  ///
  /// In en, this message translates to:
  /// **'Waiting'**
  String get localsendStatusWaiting;

  /// No description provided for @localsendStatusActive.
  ///
  /// In en, this message translates to:
  /// **'Transferring'**
  String get localsendStatusActive;

  /// No description provided for @localsendStatusCompleted.
  ///
  /// In en, this message translates to:
  /// **'Completed'**
  String get localsendStatusCompleted;

  /// No description provided for @localsendStatusCancelled.
  ///
  /// In en, this message translates to:
  /// **'Cancelled'**
  String get localsendStatusCancelled;

  /// No description provided for @localsendStatusFailed.
  ///
  /// In en, this message translates to:
  /// **'Failed: {error}'**
  String localsendStatusFailed(String error);

  /// No description provided for @localsendCancel.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get localsendCancel;

  /// No description provided for @localsendActionFailed.
  ///
  /// In en, this message translates to:
  /// **'Action failed: {error}'**
  String localsendActionFailed(String error);
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  Future<AppLocalizations> load(Locale locale) {
    return SynchronousFuture<AppLocalizations>(lookupAppLocalizations(locale));
  }

  @override
  bool isSupported(Locale locale) =>
      <String>['en', 'zh'].contains(locale.languageCode);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

AppLocalizations lookupAppLocalizations(Locale locale) {
  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'en':
      return AppLocalizationsEn();
    case 'zh':
      return AppLocalizationsZh();
  }

  throw FlutterError(
    'AppLocalizations.delegate failed to load unsupported locale "$locale". This is likely '
    'an issue with the localizations generation tool. Please file an issue '
    'on GitHub with a reproducible sample app and the gen-l10n configuration '
    'that was used.',
  );
}
