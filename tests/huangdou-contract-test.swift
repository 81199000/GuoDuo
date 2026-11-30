import Foundation
@main struct ContractTest {
    static func main() throws {
        let data = Data(#"{"ok":true,"data":{"items":[{"drama":{"id":"huangdou:a","title":"Sample","vip":false}}]}}"#.utf8)
        let titles = try HGHuangdouContract.titles(data)
        precondition(titles.count == 1 && titles[0].name == "Sample")
        let detail = Data(#"{"ok":true,"data":{"drama":{"id":"huangdou:a"},"chapters":[{"id":"a:1","currentEpisode":1},{"id":"a:2","currentEpisode":2,"vip":true}]}}"#.utf8)
        let episodes = try HGHuangdouContract.detail(detail).episodes
        precondition(episodes.count == 2 && episodes[0].number == 1 && !episodes[0].locked && episodes[1].locked)
        precondition(HGHuangdouContract.Episode(raw: ["vip": 0]).locked)
        precondition(HGHuangdouContract.Episode(raw: ["vip": NSNull()]).locked)
        let token = String(repeating: "a", count: 48)
        let asset = String(repeating: "b", count: 24) + ".m3u8"
        let plan = ["url": "http://127.0.0.1:45456/\(token)/\(asset)", "session": token]
        guard try HGHuangdouContract.plan(plan).url.host == "127.0.0.1" else { fatalError() }
        for address in ["http://192.168.1.2:45456/\(token)/\(asset)", "http://127.0.0.1:45456/another/\(asset)"] {
            do { _ = try HGHuangdouContract.plan(["url": address, "session": token]); fatalError("accepted invalid URL") } catch {}
        }
        print("Huangdou contract: ranking, detail, VIP, loopback passed")
    }
}
