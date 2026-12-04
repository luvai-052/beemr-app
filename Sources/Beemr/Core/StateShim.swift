import SwiftUI

// The Command Line Tools SDK declares `@State` as a macro whose compiler
// plugin (SwiftUIMacros) ships only with Xcode, so `@State` fails to build
// without Xcode. `@ViewState` names SwiftUI's State property wrapper directly
// and behaves exactly like `@State`.
typealias ViewState<Value> = SwiftUI.State<Value>
