"""Exercise production LLM requests against a local fixture server; no external endpoint or account."""
from pathlib import Path
import http.server,json,subprocess,tempfile,threading,time
root=Path(__file__).resolve().parents[3]
requests=[]
question_requests=[]
chunk_requests=[]
chunk_question_requests=[]
recursive_requests=[]
cancel_requests=[]
class Handler(http.server.BaseHTTPRequestHandler):
 def log_message(self,*args):pass
 def do_POST(self):
  body=json.loads(self.rfile.read(int(self.headers['Content-Length'])))
  if self.path=='/chunked':
   chunk_requests.append((body,dict(self.headers)))
   idx=len(chunk_requests)
   payload={'choices':[{'message':{'content': 'final merged summary' if '[Part 1/3]' in json.dumps(body) else f'partial #{idx}'}}]}
   status=200
  elif self.path=='/chunked-question':
   chunk_question_requests.append(body)
   idx=len(chunk_question_requests)
   payload={'choices':[{'message':{'content': 'focused merged summary' if '[Part 1/3]' in json.dumps(body) else f'focused partial #{idx}'}}]}
   status=200
  elif self.path=='/question':
   question_requests.append(body)
   payload={'choices':[{'message':{'content':'focused summary'}}]}
   status=200
  elif self.path=='/recursive':
   recursive_requests.append(body)
   idx=len(recursive_requests)
   if idx<=4:
    payload={'choices':[{'message':{'content': f'SUMMARY_{idx}_' + ('x'*1485)}}]}
   elif idx<=6:
    payload={'choices':[{'message':{'content': f'round1 merge {idx-4}'}}]}
   else:
    payload={'choices':[{'message':{'content': 'recursive final summary'}}]}
   status=200
  elif self.path=='/slow-cancel':
   cancel_requests.append(body)
   time.sleep(0.25)
   payload={'choices':[{'message':{'content': 'delayed partial'}}]}
   status=200
  else:
   requests.append((self.path,body,dict(self.headers)))
   if self.path=='/failure': payload={'error':{'message':'key SYNTHETIC-SECRET denied'}};status=401
   elif self.path=='/anthropic':payload={'content':[{'type':'text','text':'brief summary'}]};status=200
   else:payload={'choices':[{'message':{'content':'brief summary'}}]};status=200
  data=json.dumps(payload).encode();self.send_response(status);self.send_header('Content-Type','application/json');self.send_header('Content-Length',str(len(data)));self.end_headers();self.wfile.write(data)
server=http.server.ThreadingHTTPServer(('127.0.0.1',0),Handler);threading.Thread(target=server.serve_forever,daemon=True).start()
try:
 with tempfile.TemporaryDirectory(prefix='regram-summary-checks-') as directory:
  work=Path(directory)
  sources=sorted((root/'submodules/SSignalKit/SwiftSignalKit/Source').glob('*.swift'))
  subprocess.run(['xcrun','swiftc','-swift-version','5','-emit-library','-emit-module','-module-name','SwiftSignalKit']+[str(p) for p in sources]+['-emit-module-path',str(work/'SwiftSignalKit.swiftmodule'),'-o',str(work/'libSwiftSignalKit.dylib')],check=True,capture_output=True)
  (work/'Adapters.swift').write_text('''import SwiftSignalKit
public enum TranslateFetchError: Error { case network }
public func getGTranslateLang(_ code: String) -> String { code }
public func rgTranslateInChunks(_ text: String, _ language: String, maxLength: Int, chunkTimeout: Double, _ f: @escaping (String, String) -> Signal<String, TranslateFetchError>) -> Signal<String, TranslateFetchError> { fatalError("Summaries must not use translation chunking") }
''')
  (work/'Tests.swift').write_text('''import Foundation
import SwiftSignalKit
@main enum Tests { static func main() {
 let base="http://127.0.0.1:" + CommandLine.arguments[1]
 func config(_ format: RGLLMAPIFormat, _ endpoint: String) -> RGLLMTranslationConfiguration { RGLLMTranslationConfiguration(format:format,baseURL:base,endpoint:endpoint,apiKey:"SYNTHETIC-SECRET",model:"independent-summary-model",prompt:"Summarize in @toLang: @text",temperature:0.3) }
 for (format,endpoint) in [(RGLLMAPIFormat.openai,"/openai"),(.anthropic,"/anthropic")] {
  let finished=DispatchSemaphore(value:0);var value=""
  let d=llmSummarize("selected first\\n---\\nselected second",language:"en",configuration:config(format,endpoint)).start(next:{value=$0},error:{fatalError($0.message)},completed:{finished.signal()})
  precondition(finished.wait(timeout:.now()+10) == .success && value=="brief summary");d.dispose()
 }
 let oversized=DispatchSemaphore(value:0)
 let bad=llmSummarize(String(repeating:"x",count:2000001),language:"en",configuration:config(.openai,"/openai")).start(error:{_ in oversized.signal()})
 precondition(oversized.wait(timeout:.now()+1) == .success);bad.dispose()
 let failed=DispatchSemaphore(value:0);var message=""
 let failure=llmSummarize("selected",language:"en",configuration:config(.openai,"/failure")).start(error:{message=$0.message;failed.signal()})
 precondition(failed.wait(timeout:.now()+10) == .success && !message.contains("SYNTHETIC-SECRET") && message.contains("401"));failure.dispose()

 // UTF-8 & boundary-safe splitting checks
 let utf8Joined = (0..<5).map { _ in String(repeating: "中", count: 400) }.joined(separator: "\\n\\n---\\n\\n")
 let split3 = rgSummarySplitChunks(utf8Joined, maxChunkBytes: 2500)
 precondition(split3.count == 3 && split3.allSatisfy { !$0.isEmpty && $0.utf8.count <= 2500 })
 let singleLong = String(repeating: "汉", count: 900)
 let splitLine = rgSummarySplitChunks(singleLong, maxChunkBytes: 1000)
 precondition(splitLine.count == 3 && splitLine.allSatisfy { !$0.isEmpty && $0.utf8.count <= 1000 } && splitLine.joined() == singleLong)

 // Multi-batch Map-Reduce progress & output checks
 let threeMessages = [String(repeating: "a", count: 3000), String(repeating: "b", count: 3000), String(repeating: "c", count: 3000)].joined(separator: "\\n\\n---\\n\\n")
 let chunkDone=DispatchSemaphore(value:0);var events:[RGSummaryEvent]=[]
 let cd=llmSummarizeWithProgress(threeMessages,language:"en",configuration:config(.openai,"/chunked"),maxChunkBytes:4096,maxTotalBytes:2000000).start(next:{events.append($0)},error:{fatalError($0.message)},completed:{chunkDone.signal()})
 precondition(chunkDone.wait(timeout:.now()+10) == .success)
 cd.dispose()
 precondition(events == [
  .progress(.chunk(index: 1, total: 3)),
  .progress(.chunk(index: 2, total: 3)),
  .progress(.chunk(index: 3, total: 3)),
  .progress(.merge(round: 1, batchIndex: 1, batchTotal: 1)),
  .completed("final merged summary")
 ])

 // Multi-round recursive reduce checks
 let fourMessages = (1...4).map { i in String(repeating: Character(UnicodeScalar(64 + i)!), count: 3000) }.joined(separator: "\\n\\n---\\n\\n")
 let recDone=DispatchSemaphore(value:0);var recEvents:[RGSummaryEvent]=[]
 let rd=llmSummarizeWithProgress(fourMessages,language:"en",configuration:config(.openai,"/recursive"),maxChunkBytes:4096,maxTotalBytes:2000000).start(next:{recEvents.append($0)},error:{fatalError($0.message)},completed:{recDone.signal()})
 precondition(recDone.wait(timeout:.now()+10) == .success)
 rd.dispose()
 precondition(recEvents == [
  .progress(.chunk(index: 1, total: 4)),
  .progress(.chunk(index: 2, total: 4)),
  .progress(.chunk(index: 3, total: 4)),
  .progress(.chunk(index: 4, total: 4)),
  .progress(.merge(round: 1, batchIndex: 1, batchTotal: 2)),
  .progress(.merge(round: 1, batchIndex: 2, batchTotal: 2)),
  .progress(.merge(round: 2, batchIndex: 1, batchTotal: 1)),
  .completed("recursive final summary")
 ])

 // One-time question placeholder & prompt expansion checks
 let defaultTpl = "Summarize in @toLang.\\n\\n@text"
 precondition(rgLLMSummaryUserPrompt(template: defaultTpl, text: "hello", toLang: "en", question: nil) == "Summarize in English.\\n\\nhello")
 precondition(rgLLMSummaryUserPrompt(template: defaultTpl, text: "hello", toLang: "en", question: "   \\n ") == "Summarize in English.\\n\\nhello")
 let defaultFocused = rgLLMSummaryUserPrompt(template: defaultTpl, text: "hello", toLang: "en", question: "What is the release date?")
 precondition(defaultFocused == "Summarize in English.\\n\\nFocus specifically on answering this question based on the messages:\\nWhat is the release date?\\n\\nhello")

 let customTpl = "Summarize in @toLang.\\n@question\\n\\n@text"
 precondition(rgLLMSummaryUserPrompt(template: customTpl, text: "hello", toLang: "en", question: "Focus on pricing") == "Summarize in English.\\nFocus on pricing\\n\\nhello")
 precondition(rgLLMSummaryUserPrompt(template: customTpl, text: "hello", toLang: "en", question: nil) == "Summarize in English.\\n\\nhello")

 let inlineTpl = "Summarize in @toLang. Question: @question\\n\\n@text"
 precondition(rgLLMSummaryUserPrompt(template: inlineTpl, text: "hello", toLang: "en", question: "API limits") == "Summarize in English. Question: API limits\\n\\nhello")
 precondition(rgLLMSummaryUserPrompt(template: inlineTpl, text: "hello", toLang: "en", question: "") == "Summarize in English. Question:\\n\\nhello")

 let noTextTpl = "Summarize in @toLang"
 precondition(rgLLMSummaryUserPrompt(template: noTextTpl, text: "hello", toLang: "en", question: "Budget?") == "Summarize in English\\n\\nFocus specifically on answering this question based on the messages:\\nBudget?\\n\\nhello")

 // Single-pass anti-injection: placeholders inside question or text must never re-expand
 let safePrompt = rgLLMSummaryUserPrompt(template: customTpl, text: "msg mentions @question and @toLang", toLang: "en", question: "check @text and @toLang")
 precondition(safePrompt == "Summarize in English.\\ncheck @text and @toLang\\n\\nmsg mentions @question and @toLang")

 // Single request with focusQuestion
 let qDone=DispatchSemaphore(value:0);var qVal=""
 let qConfig=RGLLMTranslationConfiguration(format:.openai,baseURL:base,endpoint:"/question",apiKey:"SYNTHETIC-SECRET",model:"independent-summary-model",prompt:"Summarize in @toLang.\\nFocus: @question\\n\\n@text",temperature:0.3)
 let qd=llmSummarize("alpha\\n---\\nbeta",language:"en",configuration:qConfig,focusQuestion:"Who owns deployment?").start(next:{qVal=$0},error:{fatalError($0.message)},completed:{qDone.signal()})
 precondition(qDone.wait(timeout:.now()+10) == .success && qVal=="focused summary");qd.dispose()

 // Multi-batch Map-Reduce with focusQuestion propagates into every map chunk and final merge
 let cqDone=DispatchSemaphore(value:0);var cqVal=""
 let cqd=llmSummarize(threeMessages,language:"en",configuration:config(.openai,"/chunked-question"),maxChunkBytes:4096,maxTotalBytes:2000000,focusQuestion:"Which dates were confirmed?").start(next:{cqVal=$0},error:{fatalError($0.message)},completed:{cqDone.signal()})
 precondition(cqDone.wait(timeout:.now()+10) == .success && cqVal=="focused merged summary");cqd.dispose()

 // Mid-batch cancellation stops subsequent chunks
 let firstBatchStarted=DispatchSemaphore(value:0);var cancelEvents:[RGSummaryEvent]=[]
 let cancelDisp=llmSummarizeWithProgress(threeMessages,language:"en",configuration:config(.openai,"/slow-cancel"),maxChunkBytes:4096,maxTotalBytes:2000000).start(next:{ ev in cancelEvents.append(ev); firstBatchStarted.signal() },error:{fatalError($0.message)})
 precondition(firstBatchStarted.wait(timeout:.now()+5) == .success)
 Thread.sleep(forTimeInterval: 0.05)
 cancelDisp.dispose()
 Thread.sleep(forTimeInterval: 0.4)
 precondition(cancelEvents == [.progress(.chunk(index: 1, total: 3))])

 print("Production summaries: OpenAI/Anthropic, 2 MB cap, UTF-8 chunking, Map-Reduce, recursive merge, cancellation, and redacted errors passed.")
} }
''')
  subprocess.run(['xcrun','swiftc','-swift-version','5','-warnings-as-errors','-I',str(work),'-L',str(work),'-lSwiftSignalKit','-Xlinker','-rpath','-Xlinker',str(work),str(root/'Reza/RGGTranslate/Sources/RGLLMTranslate.swift'),str(work/'Adapters.swift'),str(work/'Tests.swift'),'-o',str(work/'tests')],check=True)
  subprocess.run([str(work/'tests'),str(server.server_port)],check=True)
  assert len(requests)==3
  for path,body,headers in requests:
   assert body['model']=='independent-summary-model' and body['temperature']==0.3
   assert 'SYNTHETIC-SECRET' not in json.dumps(body)
   if path!='/failure':assert 'selected first' in json.dumps(body) and 'selected second' in json.dumps(body)
   if path=='/anthropic':assert headers.get('x-api-key')=='SYNTHETIC-SECRET' and body['max_tokens']==4096
  assert len(chunk_requests)==4
  merge_prompt=json.dumps(chunk_requests[3][0])
  assert '[Part 1/3]' in merge_prompt and '[Part 2/3]' in merge_prompt and '[Part 3/3]' in merge_prompt and 'Summarize in English:' in merge_prompt
  assert len(question_requests)==1
  q_body=json.dumps(question_requests[0])
  assert 'Focus: Who owns deployment?' in q_body and 'alpha' in q_body
  assert len(chunk_question_requests)==4
  for idx,req in enumerate(chunk_question_requests):
   assert 'Which dates were confirmed?' in json.dumps(req), f'missing focusQuestion in chunk request #{idx}'
  assert len(recursive_requests)==7
  assert len(cancel_requests)==1
  print('Fixture server verified single requests, @question focus prompts, 4-call Map-Reduce (with and without focus question), 7-call recursive reduce, mid-batch cancellation, and zero key leaks.')
finally:server.shutdown();server.server_close()
