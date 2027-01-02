import SwiftUI

struct EssaySheet: View {
    let bookID: String
    let session: EssaySession

    var body: some View {
        EssayEditor(bookID: bookID, session: session) { scope in
            NavigationStack {
                scope.canvas(horizontalInset: 20)
                    .navigationTitle(scope.title)
                    .toolbarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .principal) {
                            scope.titleButton
                        }
                        .sharedBackgroundVisibility(.hidden)

                        ToolbarItemGroup(placement: .topBarTrailing) {
                            scope.newButton
                            scope.moreButton
                                .labelStyle(.iconOnly)
                        }
                        .sharedBackgroundVisibility(.hidden)
                    }
            }
        }
    }
}
