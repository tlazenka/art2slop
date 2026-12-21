import ShareInbox

package enum TelevisionShareConfiguration {
    package static let groupID = "group.com.muttniks.art2slop"

    package static func inbox() throws -> SharedInbox {
        // Movies are file-backed and may exceed the text/image inbox's default
        // limit. Available storage still bounds staging and import operations.
        try SharedInbox.applicationGroup(identifier: groupID, maximumFileBytes: nil)
    }
}
