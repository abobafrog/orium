import Foundation
import Network
import SwiftUI

@MainActor final class LANDiscovery:ObservableObject {
    struct Candidate:Identifiable,Equatable {let name:String;let address:String;var id:String{address}}
    @Published private(set) var candidates:[Candidate]=[]
    @Published private(set) var searching=false
    @Published private(set) var message="Поиск запускается вручную. Найденный адрес не является подтверждением доверия."
    private var browser:NWBrowser?
    private var deadline:Task<Void,Never>?
    private var generation=UUID()
    func start() {
        stop();candidates=[];searching=true;message="Поиск ORIUM Host в локальной сети…"
        let token=UUID();generation=token
        let browser=NWBrowser(for:.bonjourWithTXTRecord(type:"_orium-ssh._tcp",domain:"local."),using:.tcp)
        self.browser=browser
        browser.browseResultsChangedHandler={ [weak self] results,_ in
            MainActor.assumeIsolated {guard let self,self.generation==token else{return}
                if results.count>64 {self.stop();self.message="Слишком много объявлений. Введите известный адрес вручную.";return}
                var values:[Candidate]=[]
                for result in results {
                    guard case .bonjour(let txt)=result.metadata,txt["v"]=="1",let address=txt["endpoint"],DirectEndpoint.valid(address),case .service(let name,_,_,_)=result.endpoint else{continue}
                    let safe=String(name.filter{!$0.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains)}.prefix(64))
                    if !values.contains(where:{$0.address==address}) {values.append(Candidate(name:safe,address:address))}
                    if values.count>=16 {break}
                }
                self.candidates=values.sorted{$0.address<$1.address}
            }
        }
        browser.stateUpdateHandler={ [weak self] state in MainActor.assumeIsolated {guard let self,self.generation==token else{return};if case .waiting=state {self.message="Поиск ожидает локальную сеть или разрешение iOS."};if case .failed=state {self.stop();self.message="Поиск недоступен. Проверьте разрешение локальной сети или введите адрес вручную."}}}
        browser.start(queue:.main)
        deadline=Task { [weak self] in do{try await Task.sleep(for:.seconds(5))}catch{return};guard let self,self.generation==token else{return};self.stop();self.message=self.candidates.isEmpty ? "Host не найден. Убедитесь, что LAN и обнаружение включены на компьютере. При запрете со стороны VPN используйте Relay.":"Выберите адрес и режим подключения. SSH pin останется прежним."}
    }
    func stop() {generation=UUID();deadline?.cancel();deadline=nil;browser?.stateUpdateHandler=nil;browser?.browseResultsChangedHandler=nil;browser?.cancel();browser=nil;searching=false}
}
