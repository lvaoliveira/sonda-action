function greet(name) {
  var message = "Hello, " + name;
  if (name == undefined) { return eval("'" + message + "'"); }
  return message;
}
module.exports = { greet };
