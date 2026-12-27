import XCTest

/// Talking with a book or an article. With a book: she imports one, asks it something from the place she
/// has reached, follows a citation back into the text and clears the chat. On
/// an iPad the chat sits beside the page, in landscape; on a phone it's a sheet.
final class BookChatJourney: Journey {
    /// Three chapters of Thoreau, in the public domain.
    private let walden = """
    # Walden

    ## Economy

    When I wrote the following pages, or rather the bulk of them, I lived alone, in the woods, a mile from any neighbor, in a house which I had built myself, on the shore of Walden Pond, in Concord, Massachusetts, and earned my living by the labor of my hands only.

    The mass of men lead lives of quiet desperation. What is called resignation is confirmed desperation. From the desperate city you go into the desperate country, and have to console yourself with the bravery of minks and muskrats.

    The cost of a thing is the amount of what I will call life which is required to be exchanged for it, immediately or in the long run.

    ## Where I Lived, and What I Lived For

    I went to the woods because I wished to live deliberately, to front only the essential facts of life, and see if I could not learn what it had to teach, and not, when I came to die, discover that I had not lived.

    Our life is frittered away by detail. An honest man has hardly need to count more than his ten fingers, or in extreme cases he may add his ten toes, and lump the rest. Simplicity, simplicity, simplicity!

    Time is but the stream I go a-fishing in. I drink at it; but while I drink I see the sandy bottom and detect how shallow it is. Its thin current slides away, but eternity remains.

    ## Solitude

    This is a delicious evening, when the whole body is one sense, and imbibes delight through every pore. I go and come with a strange liberty in Nature, a part of herself.

    I find it wholesome to be alone the greater part of the time. To be in company, even with the best, is soon wearisome and dissipating. I love to be alone. I never found the companion that was so companionable as solitude.
    """

    @MainActor private var pad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    @MainActor private var composer: XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "placeholderValue == %@", "Ask the book…")).firstMatch
    }

    @MainActor
    func testABookAnswersAndItsCitationsLeadBack() throws {
        try openTheBook()

        // Signed out, the chat says what it sends before asking to sign in.
        openTheChat()
        waitFor("Sends ChatGPT your questions, marks and passages")
        sleep(1)
        shot("before signing in")
        signIn()

        // Signed in, she is back in the chat. On to the last chapter, so the answer has somewhere to lead back to.
        openTheChat()
        let contents = app.descendants(matching: .any)["Contents"].firstMatch
        XCTAssertTrue(contents.waitForExistence(timeout: 5), "The panel has no Contents")
        contents.tap()
        tapButton("Solitude")
        waitFor("This is a delicious evening", timeout: 15)
        openTheChat()

        // Every tab's name is whole, and the starters suit the chapter.
        XCTAssertTrue(composer.waitForExistence(timeout: 10), "Signed in, there’s nowhere to ask")
        for tab in ["Map", "Contents", "Chat", "Marks", "Search"] {
            XCTAssertTrue(app.descendants(matching: .any)[tab].firstMatch.exists, "The panel has no \(tab)")
        }
        sleep(1)
        shot("nothing asked yet")
        checkButtonsHaveNames("the chat")

        composer.tap()
        composer.typeText("Is he ever lonely?")
        shot("a question typed")
        app.buttons["Send"].firstMatch.tap()
        let cited = app.buttons["Open chapter 1, Economy"]
        XCTAssertTrue(cited.waitForExistence(timeout: 20), "The answer cites no chapter")
        XCTAssertTrue(app.descendants(matching: .any)["You asked: Is he ever lonely?"].exists, "The question isn’t in the chat")
        if app.keyboards.firstMatch.exists { app.swipeDown(velocity: .slow) }
        sleep(1)
        shot("answered")

        cited.tap()
        waitFor("I lived alone, in the woods")
        sleep(1)
        shot("back in the text")
        openTheChat()
        XCTAssertTrue(cited.waitForExistence(timeout: 10), "The chat forgot its answer")

        app.buttons["New chat"].tap()
        app.buttons["Clear chat"].firstMatch.tap()
        XCTAssertTrue(cited.waitForNonExistence(timeout: 5), "New chat kept the answer")
    }

    /// Signing in from the reading notes agrees to send what she opens. The
    /// chat still asks, once, before it sends her questions and marks. Agreeing
    /// with a passage in hand, she can type at once.
    @MainActor
    func testTheChatAsksBeforeTheFirstQuestion() throws {
        try openTheBook()
        app.buttons["Reading notes"].firstMatch.tap()
        // A chapter this short waits to be asked for.
        tapButton("Read it anyway")
        signIn(fromChat: false)
        if app.buttons["Close panel"].exists { app.buttons["Close panel"].tap() }
        openTheChat()
        let allow = app.buttons["Allow ChatGPT"]
        XCTAssertTrue(allow.waitForExistence(timeout: 10), "The chat didn’t ask first")
        XCTAssertFalse(composer.exists, "A question can go before she agrees")
        shot("asking first")
        app.buttons["Close panel"].firstMatch.tap()

        pickWords("mile from any neighbor")
        app.buttons["Ask about this passage"].firstMatch.tap()
        XCTAssertTrue(allow.waitForExistence(timeout: 10), "Words went to the chat before she agreed")
        XCTAssertTrue(passageCard.exists, "The chat doesn’t show the words")
        allow.tap()
        readyToAsk("agreeing")
    }

    /// Asked about before she has signed in, the words wait: signing in leads
    /// back to them, ready for her question.
    @MainActor
    func testAskingSignedOutComesBackToTheWords() throws {
        launchAsNewInstall(["-SpineOnboarded", "YES", "-SpineOpen", "first"])
        if pad { XCUIDevice.shared.orientation = .landscapeLeft }
        waitFor("eminent painter", timeout: 30)
        pickWords("eminent painter")
        app.buttons["Ask about this passage"].firstMatch.tap()
        waitFor("passages from the article")
        XCTAssertTrue(passageCard.exists, "Signed out, the chat doesn’t show the words")
        XCTAssertFalse(app.keyboards.firstMatch.exists, "There’s nothing to type in yet")
        sleep(1)
        shot("asked about, signed out")
        // Nothing here opens the chat again: it comes back by itself.
        signIn()
        readyToAsk("signing in")
    }

    /// The keyboard comes up over the chat, not over the page it is about: the
    /// page laid itself out again above the keyboard, so by the time a question
    /// was typed “this page” was another one.
    @MainActor
    func testThePageStaysPutWhileAQuestionIsTyped() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "Beside the chat, an iPad's page scrolls")
        try openTheBook(["-compactLayout", "book"])
        openTheChat()
        signIn()
        openTheChat()
        let folio = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Ch. 1 · p. 1 / ")).firstMatch
        XCTAssertTrue(folio.waitForExistence(timeout: 10), "The chat doesn’t say which page it is about")
        let before = folio.label

        composer.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        composer.typeText("What’s on this page?")
        sleep(1)
        shot("typing over the page")
        XCTAssertEqual(folio.label, before, "The keyboard laid the page out again")
        app.buttons["Send"].firstMatch.tap()
        let answer = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "On the screen: When I wrote")).firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 20), "ChatGPT wasn’t told what is on the screen")
        XCTAssertTrue(answer.label.contains("the bravery of minks and muskrats"), "The foot of the page was left out: \(answer.label)")
        shot("the page read back")
    }

    /// Words picked out in an article go to its chat with one tap on Ask. A
    /// one-tap question is about them, the answer comes, and the passage over
    /// her question leads back to its sentence.
    @MainActor
    func testWordsInAnArticleAreAskedAbout() throws {
        launchAsNewInstall(["-SpineOnboarded", "YES", "-SpineOpen", "first"])
        if pad { XCUIDevice.shared.orientation = .landscapeLeft }
        waitFor("eminent painter", timeout: 30)
        let chat = app.buttons["Chat with article"].firstMatch
        XCTAssertTrue(chat.waitForExistence(timeout: 10), "An article has no chat")
        XCTAssertTrue(app.buttons["Share"].firstMatch.exists, "The chat took Share’s place")
        sleep(1)
        shot("the essay, with its chat")

        tapOnceClear(chat)
        waitFor("passages from the article")
        shot("the article's chat, signed out")
        for tab in ["Contents", "Notes", "Chat"] {
            XCTAssertTrue(app.descendants(matching: .any)[tab].firstMatch.exists, "The panel has no \(tab)")
        }
        signIn()

        XCTAssertTrue(articleComposer.waitForExistence(timeout: 10), "Signed in, there’s nowhere to ask")
        XCTAssertTrue(app.buttons["Key takeaways"].exists, "The article’s chat opens with no starters")
        sleep(1)
        shot("nothing asked of the article yet")
        // The sheet keeps its tabs, and stays up, from one to the next.
        app.descendants(matching: .any)["Notes"].firstMatch.tap()
        waitFor("Reading ideas")
        app.descendants(matching: .any)["Chat"].firstMatch.tap()
        XCTAssertTrue(articleComposer.waitForExistence(timeout: 5), "Moving between tabs lost the chat")
        app.buttons["Close panel"].firstMatch.tap()

        pickWords("eminent painter")
        shot("words picked out")
        app.buttons["Ask about this passage"].firstMatch.tap()
        let explain = app.buttons["Explain"].firstMatch
        XCTAssertTrue(explain.waitForExistence(timeout: 10), "The words brought no quick questions")
        XCTAssertTrue(passageCard.exists, "The chat doesn’t show the words")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8), "The chat isn’t ready to type in")
        // The keyboard carries the quick questions up with it as it rises.
        usleep(600_000)
        shot("the words in the chat, over the keyboard")
        XCTAssertTrue(explain.isHittable, "The keyboard covers the quick questions")
        checkButtonsHaveNames("the chat with a passage")

        explain.tap()
        // A slow Mac's keyboard can still be rising, and Explain moves from under the tap.
        if !passageCard.waitForNonExistence(timeout: 3), explain.exists { explain.tap() }
        XCTAssertTrue(passageCard.waitForNonExistence(timeout: 10), "The words stayed on the composer after they were asked about")
        shot("reading the passage")
        waitFor("The claim is narrower than it first looks", timeout: 20)
        sleep(3)
        shot("the passage explained")
        let back = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "About: ")).firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5), "The question lost its passage")
        back.tap()
        if !pad { XCTAssertTrue(back.waitForNonExistence(timeout: 5), "The chat stayed over the page") }
        waitFor("eminent painter")
        shot("back at the words")
    }

    /// At a large accessibility size an answer is longer than the screen: a
    /// button leads back to its end.
    @MainActor
    func testALongChatInLargeTextLeadsBackToItsEnd() throws {
        let large = ["-SpineOnboarded", "YES", "-SpineOpen", "first", "-SpineSheet", "chat",
                     "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        launchAsNewInstall(large)
        signIn()
        let chat = app.buttons["Chat with article"].firstMatch
        if !articleComposer.waitForExistence(timeout: 5) { tapOnceClear(chat) }
        let starter = app.buttons["Key takeaways"].firstMatch
        XCTAssertTrue(starter.waitForExistence(timeout: 10), "The article’s chat opens with no starters")
        starter.tap()
        waitFor("The claim is narrower than it first looks", timeout: 20)
        sleep(4)
        shot("a long answer")
        let toEnd = app.buttons["Scroll to the latest"].firstMatch
        XCTAssertFalse(toEnd.exists, "At the end, there’s a way to the end")
        let middle = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
        middle.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)))
        XCTAssertTrue(toEnd.waitForExistence(timeout: 5), "Scrolled up, there’s no way back to the end")
        shot("scrolled up")
        toEnd.tap()
        XCTAssertTrue(toEnd.waitForNonExistence(timeout: 5), "The button didn’t lead to the end")
    }

    /// The same from a book, and from its Marks.
    @MainActor
    func testWordsInABookAreAskedAbout() throws {
        try openTheBook()
        openTheChat()
        signIn()
        app.buttons["Close panel"].firstMatch.tap()
        pickWords("mile from any neighbor")
        app.buttons["Ask about this passage"].firstMatch.tap()
        XCTAssertTrue(passageCard.waitForExistence(timeout: 10), "The chat doesn’t show the words")
        XCTAssertTrue(passageCard.label.hasPrefix("Selected passage, chapter 1"), passageCard.label)
        app.typeText("Why so far?")
        sleep(1)
        shot("a question about the words")
        app.buttons["Send"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Open chapter 1, Economy"].waitForExistence(timeout: 20), "The answer cites no chapter")
        sleep(1)
        shot("the words answered")

        // The same from a mark; taken off again, the composer is about the whole book.
        app.buttons["Close panel"].firstMatch.tap()
        pickWords("mile from any neighbor")
        app.switches["Highlight in blue"].firstMatch.tap()
        openTheChat()
        app.descendants(matching: .any)["Marks"].firstMatch.tap()
        let mark = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "blue")).firstMatch
        XCTAssertTrue(mark.waitForExistence(timeout: 5), "The highlight isn’t in Marks")
        mark.press(forDuration: 1.2)
        let ask = app.buttons["Ask about this passage"].firstMatch
        XCTAssertTrue(ask.waitForExistence(timeout: 5), "A mark can’t be asked about")
        shot("a mark's menu")
        ask.tap()
        XCTAssertTrue(passageCard.waitForExistence(timeout: 5), "The mark never reached the chat")
        app.buttons["Remove passage"].firstMatch.tap()
        XCTAssertTrue(passageCard.waitForNonExistence(timeout: 5), "The passage can’t be taken off")
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
    }

    // MARK: Pieces

    @MainActor
    private var articleComposer: XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "placeholderValue == %@", "Ask this article…")).firstMatch
    }

    @MainActor
    private var passageCard: XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "Selected passage")).firstMatch
    }

    /// The words are over the composer, the quick questions in reach, and the
    /// keyboard up.
    @MainActor
    private func readyToAsk(_ after: String) {
        let explain = app.buttons["Explain"].firstMatch
        XCTAssertTrue(explain.waitForExistence(timeout: 10), "After \(after), no quick questions")
        XCTAssertTrue(passageCard.exists, "After \(after), the words are gone")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "After \(after), the chat isn’t ready to type in")
        sleep(1)
        shot("ready to ask after \(after)")
        XCTAssertTrue(explain.isHittable, "After \(after), the keyboard covers the quick questions")
    }

    /// Holds a finger on the text, as a person does, until iOS selects a word
    /// of it and Spine's bar comes up.
    @MainActor
    private func pickWords(_ text: String) {
        let line = app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 15), "The page doesn’t say “\(text)”")
        let ask = app.buttons["Ask about this passage"].firstMatch
        // A sheet has just gone or the page has just come: let it settle. A
        // slow Mac still misses a press now and then, so try beside it too.
        usleep(400_000)
        for x in [0.45, 0.35, 0.6] {
            line.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.5)).press(forDuration: 1.2)
            if ask.waitForExistence(timeout: 6) {
                usleep(500_000)
                return
            }
        }
        XCTFail("Picking words brought no Ask")
    }

    /// Taps a button once whatever covered it, a sheet or the keyboard, has gone.
    @MainActor
    private func tapOnceClear(_ button: XCUIElement) {
        let clear = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND isHittable == true"), object: button)
        XCTAssertEqual(XCTWaiter().wait(for: [clear], timeout: 10), .completed, "Something covers “\(button.label)”")
        button.tap()
    }

    @MainActor
    private func openTheBook(_ arguments: [String] = []) throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "Walden.md")
        try walden.write(to: file, atomically: true, encoding: .utf8)
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        launchAsNewInstall(["-SpineOnboarded", "YES", "-SpineImport", file.path] + arguments)
        if pad { XCUIDevice.shared.orientation = .landscapeLeft }
        XCTAssertTrue(app.buttons["Chat with book"].firstMatch.waitForExistence(timeout: 30), "The book never opened")
        waitFor("I lived alone, in the woods", timeout: 20)
        let hide = app.buttons["Hide Sidebar"].firstMatch
        if pad, hide.exists, hide.isHittable { hide.tap(); sleep(1) }
    }

    @MainActor
    private func openTheChat() {
        if app.buttons["Close panel"].exists {
            app.descendants(matching: .any)["Chat"].firstMatch.tap()
        } else {
            tapOnceClear(app.buttons["Chat with book"].firstMatch)
        }
    }

    /// Signing in from the chat leads back to it.
    @MainActor
    private func signIn(fromChat: Bool = true) {
        tapButton("Continue with ChatGPT")
        allowSignInSheet(timeout: 20)
        let gotIt = app.buttons["Got it"]
        XCTAssertTrue(gotIt.waitForExistence(timeout: 45), "Signing in never finished")
        gotIt.tap()
        XCTAssertTrue(gotIt.waitForNonExistence(timeout: 5))
        if fromChat { XCTAssertTrue(app.buttons["Close panel"].firstMatch.waitForExistence(timeout: 10), "Signing in didn’t lead back to the chat") }
    }
}
