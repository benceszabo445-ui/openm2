"""Ephemeral OIDC fixture, exclusively for loopback CI. Never deploy."""
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import parse_qs, urlparse
import base64, hashlib, json, secrets, time
from cryptography.hazmat.primitives.asymmetric import ec, utils
from cryptography.hazmat.primitives import hashes

ISSUER = "http://127.0.0.1:18881"
CLIENT = "godot-ci"
REDIRECT = "http://127.0.0.1:18882/callback"
key = ec.generate_private_key(ec.SECP256R1())
public = key.public_key().public_numbers()
grants = {}

def b64(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()

def token(claims):
    body = b64(json.dumps({"alg":"ES256","kid":"ci","typ":"JWT"}).encode())+"."+b64(json.dumps(claims).encode())
    r,s = utils.decode_dss_signature(key.sign(body.encode(), ec.ECDSA(hashes.SHA256())))
    return body+"."+b64(r.to_bytes(32,"big")+s.to_bytes(32,"big"))

class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass
    def reply(self, body, status=200):
        data=json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type","application/json")
        self.send_header("Content-Length",str(len(data)))
        self.end_headers()
        self.wfile.write(data)
    def do_GET(self):
        u=urlparse(self.path)
        if u.path=="/.well-known/openid-configuration":
            self.reply({"issuer":ISSUER,"authorization_endpoint":ISSUER+"/authorize","token_endpoint":ISSUER+"/token","jwks_uri":ISSUER+"/jwks","response_types_supported":["code"],"code_challenge_methods_supported":["S256"],"id_token_signing_alg_values_supported":["ES256"]})
        elif u.path=="/jwks":
            self.reply({"keys":[{"kty":"EC","crv":"P-256","use":"sig","kid":"ci","alg":"ES256","x":b64(public.x.to_bytes(32,"big")),"y":b64(public.y.to_bytes(32,"big"))}]})
        elif u.path=="/health":
            self.reply({"ready":True})
        elif u.path=="/test-grant":
            q=parse_qs(u.query)
            nonce=q.get("nonce",[""])[0]
            challenge=q.get("challenge",[""])[0]
            subject=q.get("subject",["godot-ci-player"])[0]
            if subject not in ("godot-ci-player","Alpha","Beta"):
                self.reply({"error":"bad_subject"},400);return
            if len(nonce)!=32 or len(challenge)!=43:
                self.reply({"error":"bad_request"},400);return
            code=secrets.token_urlsafe(24)
            grants[code]=(nonce,challenge,time.time()+60,subject)
            self.reply({"code":code})
        else:
            self.reply({"error":"not_found"},404)
    def do_POST(self):
        if self.path!="/token":
            self.reply({"error":"not_found"},404);return
        n=int(self.headers.get("Content-Length","0"))
        if not 0<n<=8192:
            self.reply({"error":"invalid_request"},400);return
        form=parse_qs(self.rfile.read(n).decode())
        get=lambda k: form.get(k,[""])[0]
        grant=grants.pop(get("code"),None)
        if not grant or grant[2]<time.time() or get("grant_type")!="authorization_code" or get("client_id")!=CLIENT or get("redirect_uri")!=REDIRECT or b64(hashlib.sha256(get("code_verifier").encode()).digest())!=grant[1]:
            self.reply({"error":"invalid_grant"},400);return
        now=int(time.time())
        self.reply({"id_token":token({"iss":ISSUER,"sub":grant[3],"aud":CLIENT,"iat":now,"exp":now+300,"nonce":grant[0]}),"access_token":secrets.token_urlsafe(24),"token_type":"Bearer","expires_in":300})

HTTPServer(("127.0.0.1",18881),Handler).serve_forever()
