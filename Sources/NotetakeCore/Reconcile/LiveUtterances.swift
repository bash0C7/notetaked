/// ライブ表示の発話の一覧。同じidの`.utterance`が再び届いたら（L2・L3で文が替わった時）上書きし、無ければ足す
public enum LiveUtterances {
    /// 並びは`start`昇順で、同じ`start`では先に載っていたものが先
    public static func upsert(_ utterance: Utterance, into list: inout [Utterance]) {
        if let index = list.firstIndex(where: { $0.id == utterance.id }) {
            list[index] = utterance
        } else {
            list.append(utterance)
        }
        // `sort`は安定とは限らないので、元の位置を添えて決める
        list = list.enumerated()
            .sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }
            .map(\.element)
    }
}
