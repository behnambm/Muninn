#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build/test-module-cache
xcrun --sdk macosx swiftc -swift-version 5 -parse-as-library -module-cache-path "$PWD/build/test-module-cache" Muninn/Pairing/Session.swift Muninn/Transport/BLE/LinkState.swift Muninn/App/MuninnTheme.swift MuninnTests/SessionTests.swift -o build/MuninnSessionTests
./build/MuninnSessionTests
xcrun --sdk macosx swiftc -swift-version 5 -parse-as-library -module-cache-path "$PWD/build/test-module-cache" Muninn/Pairing/Session.swift Muninn/Notifications/CodePattern.swift Muninn/Notifications/TestNotifications.swift NotificationContent/NotificationViewController.swift Muninn/App/MuninnTheme.swift MuninnTests/NotificationTests.swift -o build/MuninnNotificationTests
./build/MuninnNotificationTests
xcrun --sdk macosx swiftc -swift-version 5 -parse-as-library -module-cache-path "$PWD/build/test-module-cache" Muninn/Transport/BLE/ConnectionJournal.swift Muninn/App/MuninnTheme.swift MuninnTests/ConnectionJournalTests.swift -o build/MuninnConnectionJournalTests
./build/MuninnConnectionJournalTests
xcrun --sdk macosx swiftc -swift-version 5 -parse-as-library -module-cache-path "$PWD/build/test-module-cache" Muninn/Pairing/Session.swift Muninn/History/SQLiteMessageStore.swift Muninn/App/MuninnTheme.swift MuninnTests/SmsTests.swift -o build/MuninnSmsTests -lsqlite3
./build/MuninnSmsTests
