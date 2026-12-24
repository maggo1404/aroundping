import AroundPingCore
import CoreTransferable
import Foundation
import UniformTypeIdentifiers

nonisolated struct CSVDeviceFile: Transferable {
    static let fileName = "AroundPing.csv"
    let devices: [Device]

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .commaSeparatedText) { file in
            Data(DeviceExport.csv(file.devices).utf8)
        }
        .suggestedFileName(fileName)
    }
}

nonisolated struct JSONDeviceFile: Transferable {
    static let fileName = "AroundPing.json"
    let devices: [Device]

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .json) { file in
            try DeviceExport.json(file.devices)
        }
        .suggestedFileName(fileName)
    }
}
