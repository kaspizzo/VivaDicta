//
//  TextInsertionFormatter.swift
//  VivaDictaKeyboard
//
//  Created by Anton Novoselov on 2025.11.29
//

import UIKit

class TextInsertionFormatter {

    struct InsertionContext {
        let textBefore: String
        let textAfter: String
        let charBeforeCursor: Character?
        let charAfterCursor: Character?
    }

    @MainActor static func getInsertionContext(from proxy: UITextDocumentProxy) -> InsertionContext {
        let textBefore = proxy.documentContextBeforeInput ?? ""
        let textAfter = proxy.documentContextAfterInput ?? ""

        return InsertionContext(
            textBefore: textBefore,
            textAfter: textAfter,
            charBeforeCursor: textBefore.last,
            charAfterCursor: textAfter.first
        )
    }

    static func formatTextForInsertion(_ text: String, context: InsertionContext?) -> String {
        guard let context = context else {
            return text
        }

        var formattedText = text
        formattedText = applySmartSpacing(formattedText, context: context)

        return formattedText
    }

    private static func applySmartSpacing(_ text: String, context: InsertionContext) -> String {
        var result = text

        if shouldAddSpaceBefore(context: context), text.first?.isPunctuation != true {
            result = " " + result
        }

        if let charAfter = context.charAfterCursor {
            if !charAfter.isWhitespace && !charAfter.isPunctuation && !(result.last?.isWhitespace ?? false) {
                result = result + " "
            }
        }

        return result
    }

    private static func shouldAddSpaceBefore(context: InsertionContext) -> Bool {
        guard let charBefore = context.charBeforeCursor else {
            return false
        }

        if charBefore.isWhitespace {
            return false
        }

        // After sentence-ending punctuation
        if charBefore == "." || charBefore == "!" || charBefore == "?" {
            return true
        }

        // After other punctuation
        if charBefore == "," || charBefore == ";" || charBefore == ":" || charBefore == "-" {
            return true
        }

        // After letters or numbers
        if charBefore.isLetter || charBefore.isNumber {
            return true
        }

        return false
    }

}
